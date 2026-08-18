# Day 1 — Terraform Fundamentals Recap + Remote State Basics
**Time budget:** ~75–90 min | **Goal:** Move from "I used it for repo/team creation" to "I understand the engine underneath, and I can stand up a production-grade backend from scratch."

---

## 1. Why this day matters for interviews

Interviewers rarely ask "what is a variable." They ask **"walk me through what happens when you run `terraform apply`"** or **"how do you handle state in a team of 10 engineers."** If you can't answer those crisply, 9+ years of DevOps experience won't save you — this is the single most-asked Terraform interview theme.

---

## 2. Concept: The Terraform Execution Workflow (in depth)

You know `init → plan → apply`. Here's what actually happens under the hood — this is what senior candidates are expected to articulate:

1. **`terraform init`**
   - Downloads provider plugins into `.terraform/providers` (matches version constraints in `required_providers`)
   - Initializes the **backend** (where state lives — local, S3, Terraform Cloud, etc.)
   - Downloads and pins any **modules** referenced (local or registry) into `.terraform/modules`
   - Writes `.terraform.lock.hcl` — a dependency lock file (like `package-lock.json`). **This must be committed to Git.**

2. **`terraform plan`**
   - Refreshes state (reads real infra to detect drift, unless `-refresh=false`)
   - Builds an in-memory **dependency graph** (DAG) of resources based on implicit/explicit references
   - Diffs desired config (HCL) vs. current state → produces an execution plan (create/update/destroy/no-op)
   - Does **not** touch the state file or real infra

3. **`terraform apply`**
   - Re-runs plan (unless you pass a saved `.tfplan` file — **best practice**: `terraform plan -out=tfplan` then `terraform apply tfplan`, so what you approved is exactly what executes)
   - Walks the DAG, executes API calls **in parallel** where there's no dependency (default `-parallelism=10`)
   - Writes results back to the **state file** after each resource operation (not just at the end — this is why a crashed apply can leave partial state)

4. **`terraform destroy`** — reverse DAG walk, deletes resources, removes from state.

### The Dependency Graph (DAG) — a favorite whiteboard question
Terraform builds a graph based on:
- **Implicit dependencies**: `subnet_id = aws_subnet.main.id` → Terraform knows subnet must exist first
- **Explicit dependencies**: `depends_on = [aws_iam_role_policy.example]` — used when there's no attribute reference but a real ordering requirement (e.g., IAM eventual consistency)

You can visualize it: `terraform graph | dot -Tsvg > graph.svg`

---

## 3. Concept: State File — What It Actually Is

The `terraform.tfstate` file is a **JSON document** that maps your HCL resource addresses to real-world resource IDs and **all their attributes** (including sensitive ones — this is why state must never sit unencrypted in Git).

Why state exists at all:
- Terraform has no way to query "all resources tagged X" across a cloud account efficiently — state is Terraform's source of truth for what it manages
- It's how Terraform calculates the diff for `plan`
- It maps HCL resource names to real ARNs/IDs

**Interview trap**: "Why not just query AWS directly every time?" → Because state also stores metadata Terraform needs (dependency ordering, resource addresses, provider config at time of creation) that isn't derivable from the cloud API alone, and because querying entire accounts on every plan doesn't scale or handle same-named resources across environments.

---

## 4. Hands-On Lab: Production-Grade S3 + DynamoDB Backend

This is the **first thing** any large enterprise Terraform setup needs. Never use local state beyond a personal sandbox.

### Step 1 — Bootstrap resources (created ONCE, manually or via a separate "bootstrap" root module — never bootstrap the backend using the backend it will host)

```hcl
# bootstrap/main.tf
# This tiny root module creates the S3 bucket + DynamoDB table that every
# OTHER Terraform root module will use as its backend.
# Run this with LOCAL state only — it's a one-time chicken-and-egg exception.

terraform {
  required_version = ">= 1.7.0"
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.50"
    }
  }
}

provider "aws" {
  region = "ap-south-1"
  profile = "personal"
}

resource "aws_s3_bucket" "tf_state" {
  bucket = "myorg-handson-tfstate"

  # Prevent accidental deletion of the bucket holding all your state
  lifecycle {
    prevent_destroy = true
  }
}

resource "aws_s3_bucket_versioning" "tf_state" {
  bucket = aws_s3_bucket.tf_state.id
  versioning_configuration {
    status = "Enabled"   # Lets you roll back a corrupted/overwritten state file
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "tf_state" {
  bucket = aws_s3_bucket.tf_state.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "aws:kms"
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_public_access_block" "tf_state" {
  bucket                  = aws_s3_bucket.tf_state.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

# DynamoDB table for state LOCKING (prevents two engineers running
# `apply` at the same time and corrupting state)
resource "aws_dynamodb_table" "tf_lock" {
  name         = "myorg-handson-tfstate-lock"
  billing_mode = "PAY_PER_REQUEST"
  hash_key     = "LockID"

  attribute {
    name = "LockID"
    type = "S"
  }

  point_in_time_recovery {
    enabled = true
  }
}
```

### Step 2 — Every other root module points at that backend

```hcl
# environments/dev/backend.tf
terraform {
  backend "s3" {
    bucket         = "myorg-example-tfstate-eu-central-1"
    key            = "dev/network/terraform.tfstate"   # per-env, per-component path
    region         = "eu-central-1"
    dynamodb_table = "myorg-example-tfstate-lock"
    encrypt        = true
  }
}
```

> **Key naming convention (interview-worthy best practice):**
> `<environment>/<component>/terraform.tfstate` — e.g. `prod/eks-cluster/terraform.tfstate`, `dev/vpc/terraform.tfstate`.
> This gives you **state isolation per component per environment** — a mistake in `dev/vpc` can never corrupt `prod/eks-cluster` because they're entirely separate state files. This is called the **"state file per component"** or **"micro state"** pattern, and it's what almost every large enterprise does instead of one giant state file.

### Terraform 1.6+ note: `S3 native locking`
Since Terraform 1.10 / AWS provider updates, S3 backend supports **native locking via S3 conditional writes** without needing DynamoDB (`use_lockfile = true`). Worth mentioning you're aware of this evolution even if your org still uses DynamoDB — shows currency.

```hcl
terraform {
  backend "s3" {
    bucket       = "myorg-example-tfstate-eu-central-1"
    key          = "dev/network/terraform.tfstate"
    region       = "eu-central-1"
    use_lockfile = true   # newer alternative to DynamoDB locking
    encrypt      = true
  }
}
```

---

## 5. Hands-On Exercise (do this today in your AWS account)

1. Create the bootstrap bucket + DynamoDB table using the config above (in a sandbox/dev account, not prod)
2. Create a second folder `environments/dev/` with the backend block pointing to it
3. Add one trivial resource (e.g., an `aws_s3_bucket` "hello-world" bucket) and run `init`, `plan`, `apply`
4. Open the AWS console → S3 → confirm your `.tfstate` file is there, versioned and encrypted
5. Deliberately run `terraform apply` from two terminals at once — observe the **lock error** from DynamoDB. This is the exact behavior interviewers ask you to explain.
6. Clean up: `terraform destroy` the hello-world bucket (keep the backend bucket for tomorrow's labs)

---

## 6. Best Practices Checklist (Day 1)

- [ ] Never use local state beyond throwaway sandboxes
- [ ] Always enable S3 versioning + encryption on the state bucket
- [ ] Always use state locking (DynamoDB or S3 native lock)
- [ ] Block all public access on the state bucket
- [ ] Use `terraform plan -out=tfplan` + `terraform apply tfplan` in CI so applied changes = reviewed changes
- [ ] Commit `.terraform.lock.hcl`, never commit `.terraform/` or `*.tfstate`
- [ ] One state file per component per environment (not one giant monolith state)
- [ ] `prevent_destroy = true` lifecycle on the state bucket itself

---

## 7. Interview Questions — Day 1

1. **Q: Walk me through exactly what happens between typing `terraform apply` and your infrastructure being created.**
   *Model answer:* Cover init → plan (refresh, diff, DAG) → apply (execute DAG in parallel, write to state incrementally). Mention `.terraform.lock.hcl` and provider plugin resolution.

2. **Q: Why do you need a remote backend instead of local state? What breaks with local state in a team?**
   *Model answer:* No locking → concurrent applies corrupt state; no shared source of truth → every engineer's local state diverges; no encryption/versioning/audit trail for a file containing sensitive attributes.

3. **Q: What's the purpose of the DynamoDB table in an S3 backend?**
   *Model answer:* Distributed lock (`LockID` as hash key) so Terraform acquires a lock before any state-modifying operation, preventing concurrent writes. Mention the newer S3-native locking alternative to show currency.

4. **Q: If your state file gets corrupted or accidentally deleted, how do you recover?**
   *Model answer:* S3 versioning → restore a previous object version. If truly gone: `terraform import` each resource back one by one (painful, and exactly why you enable versioning). Point out `prevent_destroy` on the state bucket as prevention.

5. **Q: What is the `.terraform.lock.hcl` file and why do you commit it but not `.terraform/`?**
   *Model answer:* Lock file pins exact provider versions/hashes for reproducibility across machines and CI (like a package lock file). `.terraform/` is just downloaded binaries/plugins — regenerable via `init`, shouldn't be in version control, adds bloat and platform-specific binaries.

6. **Q: How do you structure state files across dev/staging/prod for a large organization?**
   *Model answer:* State isolation per environment × per component (network, EKS, IAM, apps) using distinct S3 keys. Avoids blast radius of one huge state file; enables parallel team ownership; faster plans (smaller state = faster refresh).

7. **Q: What does `terraform refresh` do and why should you be cautious with it in CI?**
   *Model answer:* Reconciles state with real infrastructure (detects drift). In modern Terraform this happens automatically during `plan`. Caution: refreshing against a target that changed outside Terraform can surface unexpected diffs mid-pipeline; some orgs run `plan -refresh=false` in fast-feedback CI stages and a scheduled drift-detection job separately.

---

## 8. One-liners you can use verbatim in interviews

> *"We isolate state per environment and per component — network, IAM, and EKS each have their own state file under a consistent `env/component/terraform.tfstate` key — so a mistake in one component can never corrupt another, and teams can own their slice independently."*

> *"I always run `plan -out=tfplan` in CI and apply that exact saved plan, so what got reviewed in the PR is byte-for-byte what gets executed — no drift between approval and execution."*

---

**Tomorrow (Day 2):** Modules — how to design them for reuse, semantic versioning, and the registry pattern large enterprises use to publish internal modules.
