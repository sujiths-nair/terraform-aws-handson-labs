# Day 2 — Modules: Design, Versioning, and the Internal Registry Pattern
**Time budget:** ~75–90 min | **Goal:** Go from "I've used modules" to "I can design, version, and publish a module the way a platform team does at enterprise scale."

---

## 1. Why this matters for interviews

You have strong CDK construct experience (reusable, versioned, typed). Terraform modules are the direct equivalent — interviewers love comparing the two because it reveals whether you actually understand IaC *design*, not just syntax. Lean into this parallel; it's a strength, not a gap.

---

## 2. Concept: What Makes a "Good" Module (vs. just wrapping resources in a folder)

A production module is not "resources in a subfolder." It has:

| Element | Purpose |
|---|---|
| `variables.tf` | Typed, validated inputs — the module's public API |
| `main.tf` (or split logically) | Resource implementation — the "private" internals |
| `outputs.tf` | What the module exposes to callers — its public return values |
| `versions.tf` | Pinned Terraform + provider version constraints |
| `README.md` | Auto-generated via `terraform-docs` — inputs/outputs table |
| Examples folder | `examples/basic/`, `examples/complete/` — runnable usage samples |
| Tests | `terraform test` (native, since 1.6) or Terratest (Go-based) |

### Module design principles (interview gold)
- **Single responsibility**: a "VPC module" provisions networking — it should NOT also create an EKS cluster. Compose modules together instead of building a monolith.
- **Sensible defaults, but everything overridable**: `variable "enable_nat_gateway" { default = true }` — callers in dev might disable it to save cost.
- **Validate inputs at the module boundary**, don't let bad values reach the AWS API:

```hcl
variable "environment" {
  type        = string
  description = "Deployment environment name"

  validation {
    condition     = contains(["dev", "staging", "prod"], var.environment)
    error_message = "environment must be one of: dev, staging, prod."
  }
}

variable "vpc_cidr" {
  type        = string
  description = "CIDR block for the VPC"

  validation {
    condition     = can(cidrhost(var.vpc_cidr, 0))
    error_message = "vpc_cidr must be a valid CIDR block, e.g. 10.0.0.0/16."
  }
}
```

- **Use `for_each` over `count` for anything keyed by a stable identity** (subnets, teams, IAM policies) — `count` breaks/reorders resources when you remove an item from the middle of a list; `for_each` with a map keeps unrelated resources untouched.

```hcl
# BAD: removing "team-b" from the list shifts indices and Terraform
# destroys/recreates team-c and team-d unnecessarily
variable "teams" {
  default = ["team-a", "team-b", "team-c"]
}
resource "aws_iam_role" "team" {
  count = length(var.teams)
  name  = "role-${var.teams[count.index]}"
}

# GOOD: for_each keys by name — removing "team-b" only affects team-b
variable "teams" {
  type    = set(string)
  default = ["team-a", "team-b", "team-c"]
}
resource "aws_iam_role" "team" {
  for_each = var.teams
  name     = "role-${each.value}"
}
```

---

## 3. Concept: Module Sourcing & Versioning

### Local (same repo, for internal composition)
```hcl
module "vpc" {
  source = "../../modules/vpc"
}
```

### Git source with version pinning (most common in enterprises without a private registry)
```hcl
module "vpc" {
  source = "git::https://github.developer.myorg.io/platform/terraform-aws-vpc.git?ref=v2.3.1"
  # NEVER use ?ref=main — unpinned refs mean your infra changes underneath you
  # every time someone merges to the module repo. Pin to a tag.
}
```

### Private/internal Terraform Registry (larger enterprises, e.g. Terraform Enterprise/HCP or a self-hosted registry)
```hcl
module "vpc" {
  source  = "app.terraform.io/myorg/vpc/aws"
  version = "~> 2.3"   # allows 2.3.x and 2.4.x but not 3.0
}
```

### Semantic Versioning discipline for module authors
- **MAJOR** (`v3.0.0`): breaking change — renamed/removed variable, changed resource type
- **MINOR** (`v2.3.0`): new optional variable/output, backward compatible
- **PATCH** (`v2.3.1`): bug fix, no interface change

**Interview trap**: "What breaks a module's contract?" → Renaming/removing a variable or output, changing a variable's type, changing default behavior (e.g., flipping a default from `false` to `true`) — all of these are MAJOR bumps, not minor.

---

## 4. Hands-On Lab: Build a Reusable VPC Module (skeleton for tomorrow's full build)

```
modules/
└── vpc/
    ├── main.tf
    ├── variables.tf
    ├── outputs.tf
    ├── versions.tf
    └── README.md
```

```hcl
# modules/vpc/versions.tf
terraform {
  required_version = ">= 1.7.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = ">= 5.0, < 6.0"
    }
  }
}
```

```hcl
# modules/vpc/variables.tf
variable "name" {
  type        = string
  description = "Name prefix for all resources"
}

variable "vpc_cidr" {
  type        = string
  description = "CIDR block for the VPC"
}

variable "azs" {
  type        = list(string)
  description = "Availability zones to spread subnets across"
}

variable "private_subnet_cidrs" {
  type        = list(string)
  description = "CIDRs for private subnets, one per AZ"
}

variable "public_subnet_cidrs" {
  type        = list(string)
  description = "CIDRs for public subnets, one per AZ"
}

variable "enable_nat_gateway" {
  type        = bool
  default     = true
  description = "Whether to provision NAT gateways for private subnet egress"
}

variable "single_nat_gateway" {
  type        = bool
  default     = false
  description = "Use one shared NAT gateway (cost-optimized, non-HA) vs one per AZ (HA, higher cost)"
}

variable "tags" {
  type        = map(string)
  default     = {}
  description = "Common tags applied to all resources"
}
```

```hcl
# modules/vpc/outputs.tf
output "vpc_id" {
  value       = aws_vpc.this.id
  description = "The ID of the VPC"
}

output "private_subnet_ids" {
  value       = aws_subnet.private[*].id
  description = "IDs of private subnets"
}

output "public_subnet_ids" {
  value       = aws_subnet.public[*].id
  description = "IDs of public subnets"
}

output "nat_gateway_ids" {
  value       = aws_nat_gateway.this[*].id
  description = "IDs of NAT gateways (empty if disabled)"
}
```

*(Full `main.tf` implementation — subnets, route tables, NAT, IGW — is built out in Day 5's hands-on VPC lab so you're not duplicating work; today's focus is the module **contract**: variables/outputs/versioning.)*

---

## 5. Hands-On Exercise (do today)

1. Create the `modules/vpc/` skeleton above (variables.tf, outputs.tf, versions.tf) — don't write `main.tf` resources yet
2. Add the two `validation` blocks shown above and test them: pass an invalid CIDR, confirm Terraform rejects it at `plan` time with your custom error message
3. Push this module folder to its own small Git repo (or a subfolder) and reference it via `source = "git::...?ref=v0.1.0"` from a throwaway root module — practice the version-pinning syntax even before the module has real resources
4. Install `terraform-docs` (`brew install terraform-docs` or via the release binary) and run `terraform-docs markdown modules/vpc > modules/vpc/README.md` — see the auto-generated inputs/outputs table

---

## 6. Best Practices Checklist (Day 2)

- [ ] One module = one responsibility (VPC ≠ EKS ≠ IAM in the same module)
- [ ] Always pin module version (`?ref=vX.Y.Z`), never `?ref=main`
- [ ] Validate risky inputs with `validation` blocks at the module boundary
- [ ] Prefer `for_each` with maps/sets over `count` for anything identity-based
- [ ] Generate README via `terraform-docs`, keep it in CI (fail PR if README is stale)
- [ ] Version modules with semver; breaking change = major bump, documented in CHANGELOG
- [ ] Provide `examples/` folder so consumers copy-paste a working starting point

---

## 7. Interview Questions — Day 2

1. **Q: How do you decide what should be its own module vs. inline resources in a root module?**
   *Model answer:* Reusability across ≥2 consumers, a clear single responsibility, and a stable interface are the signals. If it's used once and unlikely to be reused, inlining is simpler and avoids premature abstraction.

2. **Q: How do you version and roll out a breaking change to a widely-used internal module without breaking every team using it?**
   *Model answer:* Semver major bump, keep the old major version tag available so existing consumers on `~> 2.x` are unaffected, publish a migration guide/CHANGELOG, coordinate a deprecation window, optionally provide a `moved` block or migration script.

3. **Q: What's the difference between `count` and `for_each`, and when would using the wrong one bite you in production?**
   *Model answer:* `count` indexes by position — removing a middle element shifts every subsequent resource's index, causing unnecessary destroy/recreate. `for_each` (with a map/set) keys by a stable identity, so removing one item only affects that item. Use `for_each` whenever items have a natural stable key (names, tags); `count` only for truly homogeneous, order-independent replication.

4. **Q: How do you enforce that everyone in your organization pins module versions instead of using `main`?**
   *Model answer:* Combination of code review culture, a pre-commit/CI check (regex-grep for `ref=main` in `.tf` files and fail the pipeline), and if using a private registry, only publish tagged releases (no floating branch access at all).

5. **Q: Explain `variable` validation blocks — why do them at the module level instead of relying on the AWS API to reject bad input?**
   *Model answer:* Fail fast at `plan` time with a clear, actionable message instead of a cryptic AWS API error mid-`apply` (which may leave partial state). Also documents the contract for other engineers reading the module.

6. **Q: You maintain a Terraform module used by 15 teams. How do you test changes before releasing a new version?**
   *Model answer:* `terraform validate` + `terraform fmt -check` in CI, `terraform plan` against example configurations in `examples/`, native `terraform test` (`.tftest.hcl` files) or Terratest for actual apply/destroy integration tests in a sandbox account, then tag a release only after CI passes.

---

## 8. One-liners you can use verbatim

> *"I treat a Terraform module exactly like a CDK construct — a versioned public interface of typed inputs and outputs, with validation at the boundary, so consumers get a fast, clear failure instead of a cryptic cloud API error mid-apply."*

> *"We pin every module to a semver tag, never a branch — a breaking change is always a major version bump with a migration note, so fifteen teams pulling the same module never get surprised by someone else's merge."*

---

**Tomorrow (Day 3):** State file deep dive — locking internals, drift detection, `terraform import`/`state mv`/`state rm`, and workspaces.
