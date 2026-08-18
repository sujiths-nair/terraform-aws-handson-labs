# Day 6 — Hands-On Build: EKS Cluster + IRSA via Terraform
**Time budget:** ~90 min | **Goal:** Provision a real EKS cluster with Terraform and wire up IRSA — this is your strongest topic (you scored 8/10 on IRSA already), so today is about proving you can build the *Terraform side* of what you already know from the Kubernetes side.

---

## 1. Why this matters

You know IRSA deeply from the K8s/IAM side. What often trips experienced engineers in interviews is the **Terraform plumbing**: the OIDC provider resource, the trust policy condition syntax, and the `aws-auth` ConfigMap vs. EKS Access Entries transition (a very current topic).

---

## 2. Concept: EKS Cluster Building Blocks in Terraform

```hcl
# EKS control plane needs its own IAM role
resource "aws_iam_role" "eks_cluster" {
  name = "${var.cluster_name}-cluster-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "eks.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "eks_cluster_policy" {
  role       = aws_iam_role.eks_cluster.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonEKSClusterPolicy"
}

resource "aws_eks_cluster" "this" {
  name     = var.cluster_name
  role_arn = aws_iam_role.eks_cluster.arn
  version  = var.kubernetes_version

  vpc_config {
    subnet_ids              = concat(var.private_subnet_ids, var.public_subnet_ids)
    endpoint_private_access = true
    endpoint_public_access  = true          # restrict via public_access_cidrs in prod
    public_access_cidrs     = var.cluster_public_access_cidrs
  }

  access_config {
    authentication_mode = "API_AND_CONFIG_MAP"  # modern approach — see Section 4
  }

  encryption_config {
    provider {
      key_arn = aws_kms_key.eks.arn
    }
    resources = ["secrets"]   # encrypt K8s Secrets at rest with your own KMS key
  }

  depends_on = [aws_iam_role_policy_attachment.eks_cluster_policy]
}

resource "aws_kms_key" "eks" {
  description         = "${var.cluster_name} EKS secrets encryption"
  enable_key_rotation = true
}
```

### Managed Node Group (simplest production-viable compute)
```hcl
resource "aws_iam_role" "node_group" {
  name = "${var.cluster_name}-node-group-role"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "node_group_policies" {
  for_each = toset([
    "arn:aws:iam::aws:policy/AmazonEKSWorkerNodePolicy",
    "arn:aws:iam::aws:policy/AmazonEKS_CNI_Policy",
    "arn:aws:iam::aws:policy/AmazonEC2ContainerRegistryReadOnly",
  ])
  role       = aws_iam_role.node_group.name
  policy_arn = each.value
}

resource "aws_eks_node_group" "default" {
  cluster_name    = aws_eks_cluster.this.name
  node_group_name = "${var.cluster_name}-default"
  node_role_arn   = aws_iam_role.node_group.arn
  subnet_ids      = var.private_subnet_ids   # nodes live in PRIVATE subnets

  scaling_config {
    desired_size = 3
    min_size     = 3
    max_size     = 10
  }

  update_config {
    max_unavailable = 1
  }

  instance_types = ["m6i.large"]

  depends_on = [aws_iam_role_policy_attachment.node_group_policies]
}
```

---

## 3. Concept: IRSA — The Terraform Side of What You Already Know

You know: pod → service account annotated with a role ARN → Pod Identity Webhook injects a projected token → SDK exchanges it via STS `AssumeRoleWithWebIdentity`. Here's the Terraform that makes that trust chain possible.

### Step 1 — the OIDC provider for the cluster itself (every EKS cluster has one)
```hcl
data "tls_certificate" "eks_oidc" {
  url = aws_eks_cluster.this.identity[0].oidc[0].issuer
}

resource "aws_iam_openid_connect_provider" "eks" {
  url             = aws_eks_cluster.this.identity[0].oidc[0].issuer
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = [data.tls_certificate.eks_oidc.certificates[0].sha1_fingerprint]
}
```

### Step 2 — IAM role trusted by THAT cluster's OIDC provider, scoped to a specific namespace + service account
```hcl
data "aws_iam_policy_document" "irsa_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.eks.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "${replace(aws_iam_openid_connect_provider.eks.url, "https://", "")}:aud"
      values   = ["sts.amazonaws.com"]
    }

    # THIS is the line that scopes trust to one exact ServiceAccount —
    # the Kubernetes-side equivalent of a namespace/RBAC boundary
    condition {
      test     = "StringEquals"
      variable = "${replace(aws_iam_openid_connect_provider.eks.url, "https://", "")}:sub"
      values   = ["system:serviceaccount:payments-ns:payments-app-sa"]
    }
  }
}

resource "aws_iam_role" "payments_app_irsa" {
  name               = "${var.cluster_name}-payments-app-irsa"
  assume_role_policy = data.aws_iam_policy_document.irsa_trust.json
  # Recall the earlier gap: max_session_duration controls how long the
  # temporary STS credentials the pod receives remain valid before renewal
  max_session_duration = 3600
}

resource "aws_iam_role_policy" "payments_app_s3_access" {
  name = "s3-read-only"
  role = aws_iam_role.payments_app_irsa.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["s3:GetObject"]
      Resource = "arn:aws:s3:::payments-data-bucket/*"
    }]
  })
}
```

### Step 3 — the Kubernetes-side annotation (what CDK8s/Helm would render)
```yaml
apiVersion: v1
kind: ServiceAccount
metadata:
  name: payments-app-sa
  namespace: payments-ns
  annotations:
    eks.amazonaws.com/role-arn: arn:aws:iam::123456789012:role/myorg-payments-app-irsa
```

**This closes the loop end-to-end** — you can now narrate the entire chain from Terraform-provisioned IAM role, through OIDC trust, to the Kubernetes ServiceAccount annotation you already knew.

---

## 4. Concept: `aws-auth` ConfigMap vs. EKS Access Entries (current, frequently tested)

**Legacy pattern (still common, know it):**
```hcl
resource "aws_eks_access_entry" "developer" {
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = "arn:aws:iam::123456789012:role/TerraformDeveloperRole"
  type          = "STANDARD"
}

resource "aws_eks_access_policy_association" "developer_view" {
  cluster_name  = aws_eks_cluster.this.name
  principal_arn = aws_eks_access_entry.developer.principal_arn
  policy_arn    = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSViewPolicy"

  access_scope {
    type = "cluster"
  }
}
```

**Interview trap**: *"How do IAM users/roles get Kubernetes RBAC access to an EKS cluster?"* → For a long time this required manually editing the `aws-auth` ConfigMap (mapping IAM ARN → K8s username/groups) — brittle, not natively Terraform-managed without extra providers, and a common source of "I locked myself out of my own cluster" incidents. **EKS Access Entries** (`aws_eks_access_entry` / `aws_eks_access_policy_association`, GA since EKS API `authentication_mode = "API"` or `"API_AND_CONFIG_MAP"`) are the modern, fully-Terraform-native replacement — no ConfigMap editing, and it's directly auditable via CloudTrail as native IAM/EKS API calls. Mentioning this evolution signals current knowledge.

---

## 5. Hands-On Exercise (do today)

1. Using yesterday's VPC outputs (`private_subnet_ids`, `public_subnet_ids`), provision the EKS cluster + managed node group above
2. Provision the cluster's own OIDC provider (`aws_iam_openid_connect_provider` for IRSA)
3. Create one IRSA role scoped to a real namespace/service-account name of your choosing, with a trivial S3 read-only policy
4. `aws eks update-kubeconfig --name <cluster> --region eu-central-1`, create the namespace + annotated ServiceAccount from the YAML above, and launch a quick test pod using that SA (e.g., `aws-cli` image running `aws s3 ls s3://payments-data-bucket`) — confirm it authenticates via IRSA with **zero credentials baked into the pod**
5. Create one `aws_eks_access_entry` for your own IAM role/user and confirm `kubectl` access works through it instead of (or alongside) any legacy ConfigMap entries
6. `terraform destroy` the node group + cluster when done if this is pure practice (EKS control plane billing adds up fast — don't leave it running unless you need it for further practice)

---

## 6. Best Practices Checklist (Day 6)

- [ ] Worker nodes always in private subnets, never public
- [ ] KMS envelope encryption enabled for Kubernetes Secrets (`encryption_config`)
- [ ] `endpoint_public_access` restricted via `public_access_cidrs` in production (or fully private + VPN/Direct Connect for the strictest environments)
- [ ] IRSA trust policy scoped to exact `namespace:serviceaccount`, never a wildcard `sub` condition
- [ ] Prefer EKS Access Entries over manual `aws-auth` ConfigMap edits for new clusters
- [ ] Node group IAM role carries only the 3 required managed policies, not broader permissions
- [ ] `max_session_duration` set deliberately (default 1hr is usually fine; document why if changed)

---

## 7. Interview Questions — Day 6

1. **Q: Walk me through the full IRSA trust chain, from Terraform resource to a pod making an AWS API call.**
   *Model answer:* EKS cluster has an OIDC issuer → `aws_iam_openid_connect_provider` registers that issuer as a trusted IdP in AWS IAM → an IAM role's trust policy conditions on `sub = system:serviceaccount:<ns>:<sa>` so only that exact ServiceAccount's token can assume it → the ServiceAccount is annotated with the role ARN → the Pod Identity Webhook injects a projected, auto-rotated OIDC token + env vars into any pod using that SA → the AWS SDK calls `sts:AssumeRoleWithWebIdentity` with that token to get temporary credentials.

2. **Q: Why do you condition the IRSA trust policy on the exact namespace and service account name, rather than just the OIDC provider?**
   *Model answer:* Without the `sub` condition, *any* pod in the cluster using *any* service account could potentially assume that role (since all of them share the same cluster OIDC provider) — the namespace:serviceaccount condition is what actually enforces least privilege at the workload level, equivalent to fine-grained RBAC scoping on the IAM side.

3. **Q: What replaced the `aws-auth` ConfigMap for granting cluster access, and why is it better?**
   *Model answer:* EKS Access Entries (`aws_eks_access_entry` + `aws_eks_access_policy_association`), fully manageable via Terraform/EKS API rather than editing a ConfigMap by hand. Benefits: no risk of a malformed ConfigMap locking everyone out, native CloudTrail auditability, and no dependency on `kubectl` access just to grant more `kubectl` access (a real chicken-and-egg risk with the old approach).

4. **Q: How do you encrypt Kubernetes Secrets at rest in EKS, and why isn't default EBS/etcd encryption enough?**
   *Model answer:* `encryption_config` block on `aws_eks_cluster` with a customer-managed KMS key, `resources = ["secrets"]` — this adds envelope encryption specifically for Secrets objects in etcd, on top of whatever underlying storage encryption exists, giving you key rotation control and audit trail via KMS/CloudTrail that default encryption doesn't provide.

5. **Q: What IAM policies does an EKS managed node group's IAM role need at minimum, and what does each one actually do?**
   *Model answer:* `AmazonEKSWorkerNodePolicy` (node registration/communication with the control plane), `AmazonEKS_CNI_Policy` (lets the VPC CNI attach/manage ENIs and IPs for pod networking), `AmazonEC2ContainerRegistryReadOnly` (pull images from ECR). Anything beyond these three should go on IRSA roles for specific workloads, not the node role — the node role is shared by every pod's default credentials if IRSA isn't used, so over-scoping it is a common privilege-escalation risk.

6. **Q: Session duration for IRSA-assumed roles — what controls it, and what's the trade-off in setting it too long or too short?**
   *Model answer:* `max_session_duration` on the IAM role (up to 12 hours max, capped further per-call by the SDK's requested duration). Too long: a leaked/replayed token stays valid longer, larger blast radius. Too short: more frequent STS calls/token refresh churn, though the Pod Identity Webhook handles rotation transparently so this is rarely a real operational problem — the security trade-off is the main consideration.

---

## 8. One-liners you can use verbatim

> *"The Terraform side of IRSA is really just registering the cluster's own OIDC issuer as a trusted IAM identity provider, then scoping each role's trust policy down to one exact namespace-and-service-account pair — everything downstream, the webhook injection and token exchange, is what I already run day-to-day."*

> *"We've moved fully to EKS Access Entries instead of hand-editing the aws-auth ConfigMap — it's Terraform-native, so cluster access changes go through the same PR review and CloudTrail audit trail as every other IAM change, instead of being a special-cased YAML edit that could lock us out."*

---

**Tomorrow (Day 7 — final day):** CI/CD for Terraform, policy-as-code scanning, versioning strategy, VS Code setup, and a full consolidated interview Q&A review.
