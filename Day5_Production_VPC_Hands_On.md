# Day 5 — Hands-On Build: Production-Grade Multi-AZ VPC
**Time budget:** ~90 min (this is a build day — less reading, more typing) | **Goal:** Deploy a real, enterprise-standard VPC into your AWS account, completing the module skeleton from Day 2.

---

## 1. Why this matters

VPC design questions ("walk me through your network architecture") are almost universal in senior DevOps/Cloud interviews. You need to be able to draw this from memory and justify every decision (why 3 AZs, why private+public split, why NAT per-AZ vs shared).

---

## 2. Concept: Production VPC Design Decisions (know the "why" behind each)

| Decision | Production standard | Why |
|---|---|---|
| Number of AZs | 3 (minimum) | High availability — EKS/RDS Multi-AZ requires ≥2, 3 is standard for quorum-based services |
| Subnet tiers | Public + Private (+ optionally Isolated/DB) | Public: ALBs/NAT only. Private: app workloads (EKS nodes, ECS tasks) — no direct internet inbound. Isolated: RDS with no route to internet at all |
| CIDR sizing | `/16` for VPC, `/20` or `/19` per subnet tier | Room to grow — EKS pods can consume huge numbers of IPs (especially with the VPC CNI's per-pod-IP model) |
| NAT strategy | One NAT Gateway **per AZ** in prod; one shared in dev/sandbox | Per-AZ = no cross-AZ data transfer charges + AZ-failure isolation. Shared = ~90% cost reduction, acceptable for non-prod |
| Flow logs | Enabled, sent to CloudWatch/S3 | Security investigation, compliance  |
| Tagging | `kubernetes.io/cluster/<name> = shared` on subnets | **Required** for EKS to auto-discover subnets for ALB/NLB provisioning |

---

## 3. Full Production Module: `modules/vpc/main.tf`

```hcl
# modules/vpc/main.tf

locals {
  az_count = length(var.azs)
}

resource "aws_vpc" "this" {
  cidr_block           = var.vpc_cidr
  enable_dns_support   = true
  enable_dns_hostnames = true

  tags = merge(var.tags, {
    Name = "${var.name}-vpc"
  })
}

resource "aws_internet_gateway" "this" {
  vpc_id = aws_vpc.this.id
  tags   = merge(var.tags, { Name = "${var.name}-igw" })
}

# ---------- PUBLIC SUBNETS ----------
resource "aws_subnet" "public" {
  count                   = local.az_count
  vpc_id                  = aws_vpc.this.id
  cidr_block              = var.public_subnet_cidrs[count.index]
  availability_zone       = var.azs[count.index]
  map_public_ip_on_launch = true

  tags = merge(var.tags, {
    Name                     = "${var.name}-public-${var.azs[count.index]}"
    "kubernetes.io/role/elb" = "1"   # tells EKS this subnet can host public ALBs/NLBs
  })
}

resource "aws_route_table" "public" {
  vpc_id = aws_vpc.this.id
  tags   = merge(var.tags, { Name = "${var.name}-public-rt" })
}

resource "aws_route" "public_internet_access" {
  route_table_id         = aws_route_table.public.id
  destination_cidr_block = "0.0.0.0/0"
  gateway_id              = aws_internet_gateway.this.id
}

resource "aws_route_table_association" "public" {
  count          = local.az_count
  subnet_id      = aws_subnet.public[count.index].id
  route_table_id = aws_route_table.public.id
}

# ---------- NAT GATEWAYS ----------
resource "aws_eip" "nat" {
  count  = var.enable_nat_gateway ? (var.single_nat_gateway ? 1 : local.az_count) : 0
  domain = "vpc"
  tags   = merge(var.tags, { Name = "${var.name}-nat-eip-${count.index}" })
}

resource "aws_nat_gateway" "this" {
  count         = var.enable_nat_gateway ? (var.single_nat_gateway ? 1 : local.az_count) : 0
  allocation_id = aws_eip.nat[count.index].id
  subnet_id     = aws_subnet.public[count.index].id   # NAT lives in a PUBLIC subnet
  tags          = merge(var.tags, { Name = "${var.name}-nat-${count.index}" })

  depends_on = [aws_internet_gateway.this]
}

# ---------- PRIVATE SUBNETS ----------
resource "aws_subnet" "private" {
  count             = local.az_count
  vpc_id            = aws_vpc.this.id
  cidr_block        = var.private_subnet_cidrs[count.index]
  availability_zone = var.azs[count.index]

  tags = merge(var.tags, {
    Name                              = "${var.name}-private-${var.azs[count.index]}"
    "kubernetes.io/role/internal-elb" = "1"  # internal ALBs/NLBs
  })
}

# One route table PER AZ when NAT is per-AZ, so each private subnet only
# egresses through its OWN AZ's NAT Gateway (no cross-AZ data transfer cost)
resource "aws_route_table" "private" {
  count  = var.enable_nat_gateway ? local.az_count : 1
  vpc_id = aws_vpc.this.id
  tags   = merge(var.tags, { Name = "${var.name}-private-rt-${count.index}" })
}

resource "aws_route" "private_nat_access" {
  count                  = var.enable_nat_gateway ? local.az_count : 0
  route_table_id         = aws_route_table.private[count.index].id
  destination_cidr_block = "0.0.0.0/0"
  nat_gateway_id = var.single_nat_gateway ? aws_nat_gateway.this[0].id : aws_nat_gateway.this[count.index].id
}

resource "aws_route_table_association" "private" {
  count          = local.az_count
  subnet_id      = aws_subnet.private[count.index].id
  route_table_id = var.enable_nat_gateway ? aws_route_table.private[count.index].id : aws_route_table.private[0].id
}

# ---------- FLOW LOGS (compliance / security investigation) ----------
resource "aws_flow_log" "this" {
  vpc_id               = aws_vpc.this.id
  traffic_type         = "ALL"
  log_destination_type = "cloud-watch-logs"
  log_destination      = aws_cloudwatch_log_group.flow_logs.arn
  iam_role_arn         = aws_iam_role.flow_logs.arn
}

resource "aws_cloudwatch_log_group" "flow_logs" {
  name              = "/vpc/${var.name}/flow-logs"
  retention_in_days = 90
}

resource "aws_iam_role" "flow_logs" {
  name = "${var.name}-vpc-flow-logs-role"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "vpc-flow-logs.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "flow_logs" {
  name = "${var.name}-vpc-flow-logs-policy"
  role = aws_iam_role.flow_logs.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect = "Allow"
      Action = [
        "logs:CreateLogStream", "logs:PutLogEvents",
        "logs:DescribeLogGroups", "logs:DescribeLogStreams"
      ]
      Resource = "*"
    }]
  })
}
```

### `environments/dev/main.tf` — calling the module
```hcl
module "vpc" {
  source = "../../modules/vpc"

  name       = "myorg-dev"
  vpc_cidr   = "10.0.0.0/16"
  azs        = ["eu-central-1a", "eu-central-1b", "eu-central-1c"]

  public_subnet_cidrs  = ["10.0.0.0/20", "10.0.16.0/20", "10.0.32.0/20"]
  private_subnet_cidrs = ["10.0.128.0/20", "10.0.144.0/20", "10.0.160.0/20"]

  enable_nat_gateway = true
  single_nat_gateway = true   # dev = cost-optimized, non-HA NAT

  tags = {
    Environment = "dev"
    ManagedBy   = "terraform"
    Team        = "platform"
  }
}
```

For prod, the only diff is `single_nat_gateway = false` — that's the power of a well-designed module: **one flag changes the HA posture**, no duplicated code.

---

## 4. Security Groups — Layered, Least-Privilege Pattern

```hcl
# A "base" SG for private workloads — deny by default, explicit allow
resource "aws_security_group" "private_workload" {
  name        = "${var.name}-private-workload-sg"
  description = "Base SG for EKS nodes / ECS tasks in private subnets"
  vpc_id      = aws_vpc.this.id

  egress {
    description = "Allow all outbound (NAT-controlled anyway)"
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = merge(var.tags, { Name = "${var.name}-private-workload-sg" })
}

# Separate resource (not inline `ingress` block) — lets other modules/teams
# add their own rules without editing this module's source
resource "aws_security_group_rule" "allow_intra_vpc" {
  type              = "ingress"
  from_port         = 0
  to_port           = 65535
  protocol          = "tcp"
  cidr_blocks       = [var.vpc_cidr]
  security_group_id = aws_security_group.private_workload.id
  description       = "Allow intra-VPC traffic between workloads"
}
```

**Interview trap**: *"Inline `ingress`/`egress` blocks inside `aws_security_group` vs. separate `aws_security_group_rule` resources — which do you prefer and why?"* → Separate rule resources, because inline blocks cause Terraform to treat the entire rule set as one unit — any team/module adding a rule to a shared SG via inline blocks will conflict/overwrite others' rules. Separate resources are additive and safe for multiple owners.

---

## 5. Hands-On Exercise (do today — this is the main lab)

1. Complete `modules/vpc/main.tf` above inside your Day 2 module skeleton
2. Deploy it to your dev/sandbox account via `environments/dev/`
3. Confirm in the AWS Console: 3 public + 3 private subnets, 1 NAT gateway (since `single_nat_gateway = true`), route tables correctly associated
4. Check the `kubernetes.io/role/elb` and `kubernetes.io/role/internal-elb` tags are present — tomorrow's EKS cluster will rely on them for auto-discovery
5. Verify flow logs are landing in the CloudWatch log group
6. Change `single_nat_gateway = false`, run `terraform plan` — observe it needs to create 2 more NAT gateways + EIPs + route tables, **without touching existing public/private subnets** (confirms your module's blast radius is scoped correctly)
7. `terraform destroy` if this is a pure sandbox test, or leave it running if you're building toward tomorrow's EKS lab (recommended — you need this VPC for Day 6)

---

## 6. Best Practices Checklist (Day 5)

- [ ] Minimum 3 AZs for any workload requiring HA
- [ ] Public/private subnet split — nothing stateful or internal ever gets a public IP
- [ ] NAT per-AZ in production, shared NAT acceptable in dev/sandbox only
- [ ] `kubernetes.io/role/elb` and `/internal-elb` tags present if EKS will consume this VPC
- [ ] VPC Flow Logs enabled with sensible retention (compliance-driven, often 90+ days in regulated enterprises)
- [ ] Security group rules as separate `aws_security_group_rule` resources, not inline, when multiple teams/modules may extend them
- [ ] CIDR sized generously (`/16` VPC) — resizing a live VPC's CIDR later is painful

---

## 7. Interview Questions — Day 5

1. **Q: Walk me through your VPC design for a production EKS environment.**
   *Model answer:* 3 AZs, public subnets for ALB/NAT only, private subnets for EKS worker nodes, one NAT Gateway per AZ for HA and to avoid cross-AZ data charges, route tables scoped per-AZ, flow logs for audit, and the required `kubernetes.io/role/*` tags for the AWS Load Balancer Controller's subnet auto-discovery.

2. **Q: Why put NAT Gateways in the public subnet even though private workloads use them?**
   *Model answer:* A NAT Gateway needs a route to the Internet Gateway to translate outbound private traffic — that route only exists in a public subnet. The NAT Gateway itself gets an Elastic IP and sits in the public subnet, while private subnets route `0.0.0.0/0` traffic *to* that NAT Gateway's ENI.

3. **Q: What's the cost/availability trade-off between one shared NAT Gateway vs. one per AZ?**
   *Model answer:* Shared: ~1/3 the cost, but a single point of failure and cross-AZ data transfer charges for traffic from other AZs routing through it. Per-AZ: full AZ-failure isolation, no cross-AZ transfer fees, but N× the NAT Gateway hourly + data processing cost. Production defaults to per-AZ; dev/sandbox typically uses shared.

4. **Q: Why avoid inline `ingress`/`egress` blocks on `aws_security_group` in a shared/team-owned module?**
   *Model answer:* Inline rule blocks make Terraform manage the *entire rule set* as one unit tied to that resource — if two different Terraform configs/teams try to add rules to the same SG via inline blocks, whichever applies last silently overwrites the other's rules. Separate `aws_security_group_rule` resources are additive and safe for shared ownership.

5. **Q: What VPC subnet tags does EKS rely on, and what happens if they're missing?**
   *Model answer:* `kubernetes.io/role/elb` (public) and `kubernetes.io/role/internal-elb` (private), plus `kubernetes.io/cluster/<cluster-name> = shared` (or `owned`). Without them, the AWS Load Balancer Controller can't auto-discover which subnets to place ALBs/NLBs into when a `Service` of type `LoadBalancer` or an `Ingress` is created — you'd have to specify subnets manually via annotations every time.

6. **Q: How would you size your VPC CIDR for an EKS cluster, and what's a mistake people make here?**
   *Model answer:* Size generously (`/16`) because the default VPC CNI assigns a real VPC IP to every pod (not just nodes) — a busy cluster can exhaust a small CIDR fast. Mistake: undersizing subnets (e.g., `/24`) then hitting `InsufficientFreeAddressesInSubnet` errors as pod count scales, requiring a painful subnet/CIDR migration later. (Also worth mentioning: VPC CNI custom networking or prefix delegation can reduce IP consumption if CIDR space is genuinely constrained.)

---

## 8. One-liners you can use verbatim

> *"Our module exposes a single `single_nat_gateway` flag — dev runs cost-optimized with one shared NAT, prod flips that one flag to get a NAT Gateway per AZ for full failure isolation, with zero duplicated Terraform code between environments."*

> *"We tag every subnet with the EKS discovery tags up front at the VPC layer, so the Load Balancer Controller can auto-discover placement — no manual subnet annotations needed on every Ingress."*

---

## 9. Bonus Hands-On: EC2 Web Server, Public vs. Private, Fronted by an ALB

**Goal:** Prove, with a real HTTP request in a browser, why "private subnet" doesn't mean "unreachable" — it means "unreachable *without* a fronting service." This is the exact pattern behind every "internet-facing ALB → private EKS/ECS workload" architecture you'll be asked to defend in interviews.

Add a new component alongside `networking/`, wired to it via `terraform_remote_state` rather than hardcoded IDs — the same state-chaining pattern flagged back in Day 2 as the mechanism for passing `vpc_id`/subnet IDs between root modules.

```
day-5-lab/environments/dev/
├── networking/      (from section 3 above)
└── compute/         (NEW)
    ├── versions.tf
    ├── backend.tf
    ├── variables.tf
    ├── main.tf
    └── outputs.tf
```

### What gets built

| Instance | Subnet | Public IP? | How you reach it |
|---|---|---|---|
| `public_web` | public | Yes | Directly, `http://<public-ip>` — its own SG allows `0.0.0.0/0:80` |
| `private_web` | private | No | Only through an ALB in front of it — its SG allows port 80 **only from the ALB's SG**, never from the internet |

Both run the same user-data script: install `httpd`, query the **IMDSv2** metadata endpoint (token-based — `curl -X PUT .../api/token` then pass it as a header on every metadata call) for instance ID / private IP / public IP, and render them into a static "Hello from Myuser" page.

### `compute/main.tf` — key resources

```hcl
data "terraform_remote_state" "networking" {
  backend = "s3"
  config = {
    bucket = "myorg-handson-tfstate"
    key    = "dev/day5-networking/terraform.tfstate"
    region = "ap-south-1"
  }
}

locals {
  vpc_id                 = data.terraform_remote_state.networking.outputs.vpc_id
  public_subnet_ids      = data.terraform_remote_state.networking.outputs.public_subnet_ids
  private_subnet_ids     = data.terraform_remote_state.networking.outputs.private_subnet_ids
  private_workload_sg_id = data.terraform_remote_state.networking.outputs.private_workload_sg_id
}

# Public instance — SG allows 0.0.0.0/0:80 directly (the exposed comparison case)
resource "aws_instance" "public_web" {
  subnet_id                   = local.public_subnet_ids[0]
  vpc_security_group_ids      = [aws_security_group.public_web.id]
  associate_public_ip_address = true
  # ...
}

# Private instance — no public IP, reuses the vpc module's private_workload SG
resource "aws_instance" "private_web" {
  subnet_id              = local.private_subnet_ids[0]
  vpc_security_group_ids = [local.private_workload_sg_id]
  # ...
}

# ALB in the public subnets, fronting ONLY the private instance
resource "aws_lb" "web" {
  internal        = false
  security_groups = [aws_security_group.alb.id]
  subnets         = local.public_subnet_ids
}

resource "aws_lb_target_group" "private_web" {
  port     = 80
  protocol = "HTTP"
  vpc_id   = local.vpc_id
}

resource "aws_lb_target_group_attachment" "private_web" {
  target_group_arn = aws_lb_target_group.private_web.arn
  target_id        = aws_instance.private_web.id
  port              = 80
}

resource "aws_lb_listener" "http" {
  load_balancer_arn = aws_lb.web.arn
  port              = 80
  protocol          = "HTTP"
  default_action {
    type             = "forward"
    target_group_arn = aws_lb_target_group.private_web.arn
  }
}

# The permission hop, separate from the routing hops above — an additive
# rule on the vpc module's private_workload SG, same pattern as its own
# sg.tf. Source is another SG, not a CIDR, so only the ALB's ENI qualifies.
resource "aws_security_group_rule" "alb_to_private_web" {
  type                     = "ingress"
  from_port                = 80
  to_port                  = 80
  protocol                 = "tcp"
  source_security_group_id = aws_security_group.alb.id
  security_group_id        = local.private_workload_sg_id
}
```

### Commands

```bash
cd day-5-lab/environments/dev/compute
terraform init
terraform plan
terraform apply

terraform output public_instance_url   # e.g. http://13.x.x.x — direct hit
terraform output alb_url               # e.g. http://day5-webapp-alb-xxx.ap-south-1.elb.amazonaws.com
```

Open both URLs in a browser. Give the ALB ~30-60s after apply for target health checks to pass before the ALB URL responds. Each page renders its own instance ID + private IP; the public instance additionally shows its public IP, while the private instance's page correctly shows `N/A (private subnet)` for that field.

### Tracing the request path — this is the part interviewers actually probe on

There are **two independent things** happening between a browser hitting the ALB and the private instance answering, and conflating them is the most common gap:

1. **Routing (where AWS sends the packet)** — `aws_lb_listener` binds the ALB to a target group by ARN; `aws_lb_target_group_attachment` is what actually registers the private instance *into* that target group (a separate resource, not an attribute of the target group itself — same "additive, multi-owner-safe" pattern as `aws_security_group_rule` from section 4). Verify in console: **EC2 → Load Balancers → Listeners tab** (shows the forward action), then **EC2 → Target Groups → Targets tab** (shows the instance registered, health = healthy).

2. **Permission (whether the packet is allowed to arrive at all)** — the `aws_security_group_rule` above isn't a routing object and won't show up next to the ALB/TG in the console under any "mapping" view. It's an inbound rule *on the private instance's own SG*, scoped by `source_security_group_id` instead of a CIDR block — identity-based, not IP-based, so only traffic actually originating from an ENI wearing the ALB's SG is allowed through. Verify in console: **EC2 → Security Groups → (the private_workload SG) → Inbound rules tab** — the source column shows the ALB's SG ID, not a CIDR.

If step 2 is missing, step 1 still "works" mechanically — the ALB still forwards — but the private instance refuses the connection at the OS/network layer, and the target group flips to **unhealthy** within ~30 seconds even though nothing changed in the ALB→TG→attachment chain. Proving this yourself (comment out the `aws_security_group_rule`, re-`apply`, watch target health flip) is a fast way to internalize that routing and permission are two separate control planes stacked on the same request path — not one "mapping."

**Interview framing:** *"The private instance never has a public IP or a route accepting unsolicited inbound internet traffic — the ALB is the only internet-facing object. Getting a request from the ALB to the instance requires both a routing decision (listener → target group → registered target) and a security-group rule scoped to the ALB's own SG as the source, not a CIDR — that's what makes it safe to expose the workload without exposing the instance."*

### Cleanup

```bash
terraform destroy
```
ALB + running EC2 instances bill hourly — don't leave this up longer than the exercise needs.

---

**Tomorrow (Day 6):** EKS cluster + IRSA provisioning end-to-end in Terraform, built on top of today's VPC.
