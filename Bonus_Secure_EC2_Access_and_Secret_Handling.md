# Bonus Day — Secure EC2 Access & Keeping Secrets Out of State/Logs/HCL
**Time budget:** ~60–75 min | **Slot this in wherever fits — pairs naturally with Day 4 (Credential Management).**
**Goal:** Never SSH with a key pair again, and know exactly which secret-handling techniques actually keep a value out of the state file — not just out of console output.

---

## PART A — Secure Access to EC2 Instances (No Exposed Credentials)

### 1. The old, insecure pattern (know it so you can explain why you don't do it)
```hcl
# AVOID: SSH key pair, open port 22, credential to distribute/rotate/lose
resource "aws_key_pair" "bad_example" {
  key_name   = "my-ec2-key"
  public_key = file("~/.ssh/id_rsa.pub")
}

resource "aws_security_group_rule" "bad_ssh" {
  type              = "ingress"
  from_port         = 22
  to_port           = 22
  protocol          = "tcp"
  cidr_blocks       = ["0.0.0.0/0"]   # or even a "restricted" office IP — still a standing door
  security_group_id = aws_security_group.example.id
}
```
Problems: a private key file to distribute and protect, port 22 is an attack surface even when "restricted," no centralized session audit, key rotation is a manual/manual-adjacent process, and losing the key means losing access (or worse, someone else finding it).

### 2. The production pattern: SSM Session Manager (zero inbound ports, zero keys)

**How it works:** the EC2 instance has an IAM role with SSM permissions. The SSM Agent (pre-installed on Amazon Linux 2/2023, Ubuntu AMIs from AWS) polls SSM over an **outbound** HTTPS connection — no inbound port ever needs to be open. You connect via `aws ssm start-session`, authenticated entirely by your own IAM identity (which can itself be short-lived SSO/AssumeRole credentials from Day 4).

```hcl
resource "aws_iam_role" "ec2_ssm" {
  name = "${var.name}-ec2-ssm-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "ssm_core" {
  role       = aws_iam_role.ec2_ssm.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_instance_profile" "ec2_ssm" {
  name = "${var.name}-ec2-ssm-profile"
  role = aws_iam_role.ec2_ssm.name
}

resource "aws_instance" "app" {
  ami                    = var.ami_id
  instance_type          = "t3.medium"
  subnet_id              = var.private_subnet_id   # private subnet — no public IP at all
  iam_instance_profile   = aws_iam_instance_profile.ec2_ssm.name
  vpc_security_group_ids = [aws_security_group.app_no_ssh.id]

  # No key_name argument at all — no SSH key pair exists for this instance
  metadata_options {
    http_tokens   = "required"   # enforce IMDSv2 — blocks SSRF-based credential theft from IMDSv1
    http_endpoint = "enabled"
  }

  tags = merge(var.tags, { Name = "${var.name}-app" })
}

# Security group with NO inbound rules at all — SSM needs none
resource "aws_security_group" "app_no_ssh" {
  name   = "${var.name}-app-sg"
  vpc_id = var.vpc_id

  egress {
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = ["0.0.0.0/0"]   # HTTPS out to reach the SSM/S3/EC2Messages endpoints
  }
}
```

**If the instance has no internet route at all (fully private, no NAT):** add VPC Interface Endpoints for SSM so the polling stays entirely inside your VPC:
```hcl
resource "aws_vpc_endpoint" "ssm" {
  vpc_id              = var.vpc_id
  service_name        = "com.amazonaws.eu-central-1.ssm"
  vpc_endpoint_type   = "Interface"
  subnet_ids          = var.private_subnet_ids
  security_group_ids  = [aws_security_group.vpc_endpoints.id]
  private_dns_enabled = true
}
# Repeat for com.amazonaws.<region>.ssmmessages and .ec2messages — all three
# are required for Session Manager to function without any internet egress.
```

**Connecting (no key, fully IAM-audited):**
```bash
aws ssm start-session --target i-0abcdef1234567890
```
Every keystroke of that session **can be logged** to S3/CloudWatch (`aws_ssm_document` + session preferences), giving you a full audit trail no SSH setup provides by default.

### 3. Port forwarding through SSM (replaces a bastion host entirely)
```bash
# Forward local port 8443 to a private RDS/internal service through the instance
aws ssm start-session \
  --target i-0abcdef1234567890 \
  --document-name AWS-StartPortForwardingSessionToRemoteHost \
  --parameters '{"host":["internal-db.cluster.local"],"portNumber":["5432"],"localPortNumber":["8443"]}'
```
This is the direct replacement for maintaining a **bastion/jump host** — no standing EC2 instance dedicated just to being an SSH hop, no bastion security group to lock down, no bastion patching lifecycle.

### 4. EC2 Instance Connect (lighter alternative, still keyless)
For cases where you specifically need SSH-protocol access (some legacy tooling expects it): EC2 Instance Connect pushes a **short-lived (60 second) public key** to the instance via the API at connection time — you never manage or store a persistent key pair.
```bash
aws ec2-instance-connect send-ssh-public-key \
  --instance-id i-0abcdef1234567890 \
  --instance-os-user ec2-user \
  --ssh-public-key file://temp_key.pub
```
Requires `ec2-instance-connect` IAM permission + the agent installed; still needs port 22 open (a real trade-off vs. SSM), so SSM Session Manager is the stronger default unless something specifically requires raw SSH.

---

## PART B — Keeping Secrets Truly Out of State, Logs, and `main.tf`

### 1. Recap the gap from Day 4
Pulling a secret from Secrets Manager avoids hardcoding it in `.tf` source — but the moment that value is assigned to a resource argument (e.g., `password = data.aws_secretsmanager_secret_version.x.secret_string`), Terraform **writes it into the state file in plaintext** as part of that resource's recorded attributes. `sensitive = true` only redacts console/log output, not state content.

### 2. Write-only arguments (Terraform 1.11+, provider-dependent) — the actual fix
Some resources now support **`_wo` (write-only) argument variants**. A write-only argument's value is used during the apply operation but is **never persisted to state at all** — not even encrypted, it's simply absent from the state's JSON.

```hcl
# Example pattern for a resource exposing a write-only password argument
# (check the specific resource's docs for which arguments support this —
# adoption is still expanding across the AWS provider resource by resource)
resource "aws_db_instance" "app" {
  # ... other config ...

  password_wo         = var.db_password_wo
  password_wo_version = 1   # bump this integer to force a rotation/re-apply
}

variable "db_password_wo" {
  type      = string
  sensitive = true
  ephemeral = true   # Terraform 1.10+ ephemeral values — never stored in state OR plan files
}
```
**Interview-worthy point**: this is a genuinely new capability, not just convention — it's worth explicitly distinguishing "we mark things `sensitive`" (redacts output, still in state) from "we use write-only + ephemeral arguments" (never touches state at all). Coverage across AWS provider resources is still growing, so check per-resource before assuming it's available.

### 3. The most robust pattern: never let Terraform see the secret value at all
For anything highly sensitive (DB passwords, API keys), the strongest pattern is having the **workload itself** fetch the secret at runtime, so Terraform's job is only to grant *permission* to read it — never to read/hold the value itself:

```hcl
# Terraform's only job: create the secret placeholder and grant IAM access.
# It never reads secret_string as a data source anywhere in this config.
resource "aws_secretsmanager_secret" "db_password" {
  name = "prod/rds/app-db-password"
}
# The actual secret VALUE is set out-of-band (manually, or via a separate
# tightly-scoped rotation Lambda) — never via `aws_secretsmanager_secret_version`
# in the same Terraform run that other engineers can read state for.

resource "aws_iam_role_policy" "app_read_secret" {
  name = "read-db-password"
  role = aws_iam_role.app_task_role.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["secretsmanager:GetSecretValue"]
      Resource = aws_secretsmanager_secret.db_password.arn
    }]
  })
}
```
The application (ECS task role / EC2 instance role / IRSA role) then calls `GetSecretValue` itself at startup using its own IAM identity. **The secret value never exists inside Terraform's process, plan file, or state at any point.**

### 4. Log-level leakage — a subtler gap than most people check
`sensitive = true` redacts normal CLI output, but setting `TF_LOG=TRACE` for debugging can still print raw HTTP request/response bodies **some providers send to the AWS API**, which may include the plaintext value regardless of the `sensitive` flag (the flag is a Terraform-core UI concept; it doesn't reach into a provider's own debug logging). Practical mitigation: never run `TF_LOG=TRACE` against real secret-touching applies in shared/CI logs; if you must debug, do it against dummy values in a sandbox.

### 5. Bonus: `sops` + KMS for secrets that DO need to live in a repo (encrypted)
When a value must be version-controlled (e.g., an encrypted config file consumed by an app, not by Terraform directly), use `sops` to keep only ciphertext in Git:
```bash
sops --encrypt --kms arn:aws:kms:eu-central-1:111111111111:key/abcd-1234 secrets.dec.yaml > secrets.enc.yaml
```
```hcl
data "external" "sops_secrets" {
  program = ["sops", "-d", "--output-type", "json", "${path.module}/secrets.enc.yaml"]
}
```
Same caveat applies: once `data.external.sops_secrets.result` is used in a resource argument, the **decrypted** value still lands in state — `sops` protects the Git repo, not the state file. Combine with write-only arguments or runtime-fetch (Section 3) for true end-to-end protection.

---

## 3. Hands-On Exercise

1. Launch an EC2 instance in a private subnet with the SSM IAM role/instance profile above, **no key pair, no inbound SG rules**. Confirm `aws ssm start-session --target <id>` gets you a shell.
2. If your instance has no NAT/internet route, add the three SSM VPC interface endpoints and confirm the session still connects.
3. Try SSM port-forwarding to reach a second private resource (even just another EC2 instance's port 80 running a test web server) — replicate the "bastion" use case without a bastion.
4. Create a Secrets Manager secret, grant an EC2/ECS role `GetSecretValue`, and write a tiny startup script/user-data that fetches it via the AWS CLI — confirm the value never appears anywhere in your `terraform show` state output.
5. If your AWS provider version supports it, find one resource with a `_wo` write-only argument (check the AWS provider changelog/docs — coverage is expanding) and test that its value is genuinely absent from `terraform show -json`.

---

## 4. Interview Questions — Bonus

1. **Q: How do you give engineers shell access to a production EC2 instance without SSH keys or open port 22?**
   *Model answer:* IAM instance profile with `AmazonSSMManagedInstanceCore`, SSM Session Manager for interactive access — outbound-only agent polling, zero inbound security group rules needed, and every session is IAM-authenticated and optionally fully logged to S3/CloudWatch for audit.

2. **Q: How would you replace a bastion host in your architecture?**
   *Model answer:* SSM Session Manager port forwarding (`AWS-StartPortForwardingSessionToRemoteHost`) tunnels to any private resource through an instance's SSM agent — no dedicated bastion EC2 instance, no bastion security group, no bastion OS patching lifecycle to maintain.

3. **Q: Does marking a Terraform variable `sensitive` keep a secret out of the state file?**
   *Model answer:* No — `sensitive` only redacts CLI/plan output. The value is still stored in plaintext in state. Real protection requires either write-only/ephemeral arguments (value never persisted to state at all, Terraform 1.10/1.11+), or architecting so Terraform never reads the value in the first place — grant IAM access and let the workload fetch it itself at runtime.

4. **Q: What's the most robust way to keep a database password completely out of Terraform's state file?**
   *Model answer:* Don't have Terraform read the secret value at all — Terraform creates the Secrets Manager secret resource and grants IAM read permission to the application's role; the application calls `GetSecretValue` itself at runtime using its own credentials. Where the specific resource supports it, write-only (`_wo`) arguments combined with `ephemeral` variables are the newer native mechanism for cases where Terraform must set the value itself.

5. **Q: What's a risk with `TF_LOG=TRACE` debugging that people miss even when using `sensitive = true`?**
   *Model answer:* Trace-level logging can capture raw provider-to-API HTTP payloads, which may include plaintext secret values regardless of the Terraform-core `sensitive` flag (that flag governs Terraform's own UI, not a provider's internal debug logging). Avoid trace logging against real secrets in shared/CI log storage.

---

## 5. One-liners you can use verbatim

> *"We don't use SSH keys or bastion hosts at all — every instance gets an SSM-enabled instance profile with zero inbound security group rules, and engineers connect via Session Manager, which gives us full IAM-based auth and an optional session audit trail we never had with SSH."*

> *"For anything highly sensitive, Terraform never reads the secret value itself — it only provisions the Secrets Manager entry and grants the application's own IAM role read access, so the value never touches Terraform's state or plan files at all."*
