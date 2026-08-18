# Additional Notes — Q&A Log

Q&A explanations and troubleshooting write-ups captured during the [Terraform AWS Hands-On Labs](README.md) sessions, in the order the questions came up. Content is unchanged from the original sessions.

## Contents

- [AWS Account & Credentials Setup](#aws-account--credentials-setup)
- [Day 1 — Fundamentals & Remote State](#day-1--fundamentals--remote-state)
- [Day 2 — Modules, Versioning & Design](#day-2--modules-versioning--design)
- [Day 3 — State File Deep Dive](#day-3--state-file-deep-dive)
- [Day 4 — Credential Management & Security](#day-4--credential-management--security)
- [Repo Maintenance](#repo-maintenance)

---

## AWS Account & Credentials Setup

#### Q: I have a personal AWS account with no AWS Organization / IAM Identity Center set up. What's the secure way to give Terraform credentials?

**A:** For a single personal account (no AWS Organization), IAM Identity Center/SSO isn't set up. There are two secure options:

**Option A: IAM user with access keys (recommended for personal accounts)**

This is the standard, correctly-scoped approach for solo/personal AWS usage.

1. Log into AWS Console with your root account → search for IAM.
2. Create a dedicated IAM user (don't use root credentials for Terraform, ever):
   - IAM → Users → Create user → name it e.g. `terraform-cli`.
   - Do NOT give console access unless you need it — this user is just for CLI/API.
3. Attach permissions: for learning, `AdministratorAccess` is fine temporarily; note that in real production you'd scope this down to only what Terraform needs.
4. Enable MFA on your root account (separate from this user) if you haven't — root account security matters even for personal accounts.
5. Create access keys:
   - Select the `terraform-cli` user → Security credentials tab → Create access key → choose "Command Line Interface (CLI)" use case.
   - Copy the Access Key ID and Secret Access Key (shown once).
6. Configure locally:
   ```bash
   aws configure --profile personal
   # paste Access Key ID, Secret Access Key, region (e.g. us-east-1), output format (json)
   ```
7. Verify:
   ```bash
   AWS_PROFILE=personal aws sts get-caller-identity
   ```
8. Terraform provider block:
   ```hcl
   provider "aws" {
     region  = "us-east-1"
     profile = "personal"
   }
   ```

**Option B: Enable IAM Identity Center yourself (if you specifically want to practice SSO-based auth)**

Since it's a personal account, you can turn Identity Center on solo — AWS auto-creates an Organization for you:

1. AWS Console → search IAM Identity Center → Enable.
2. It creates an Organization automatically (just for your account — no extra cost for one account).
3. Under Users, create yourself a user + password.
4. Under Permission sets, create one (e.g. `AdministratorAccess`).
5. Under AWS accounts, assign your account + permission set to your user.
6. Your SSO start URL will appear on the Identity Center dashboard, something like `https://d-xxxxxxxxxx.awsapps.com/start`.
7. Then:
   ```bash
   aws configure sso --profile personal
   # paste that start URL when prompted, pick region/account/role
   aws sso login --profile personal
   ```

---

## Day 1 — Fundamentals & Remote State

#### Q: What does the `terraform apply` confirmation prompt do, and how do I automate around it safely?

**A:** That confirmation prompt is `terraform apply`'s built-in safety check — asking you to type `yes` before it touches real infrastructure. For automation you have two real options, with different risk profiles:

**Option 1: `-auto-approve` flag (simplest, but skips human review)**
```bash
terraform apply -auto-approve
```
This suppresses the prompt entirely. Fine for personal learning/sandbox scripts, but risky in a real pipeline — nothing stops a bad plan (e.g., an unintended destroy) from executing unattended.

**Option 2: Plan/apply split (the actual production pattern)**

This is what real CI/CD pipelines do — separate the plan (review) from the apply (execute):
```bash
terraform plan -out=tfplan
terraform apply tfplan
```
Key detail: `terraform apply <planfile>` never shows the interactive prompt — applying a saved plan is treated as already-approved, since the plan file is immutable and was generated/reviewed beforehand. No `-auto-approve` needed.

This gives you an actual artifact (`tfplan`) that can be:
- Reviewed as CI output before the apply step runs
- Gated behind a manual approval step in your CI system (e.g., GitHub Actions environment protection rules, GitLab manual jobs)
- Stored/audited for compliance

Recommended workflow automation shape:
```bash
# conceptual CI pipeline
- terraform init
- terraform plan -out=tfplan       # generates plan, posts to PR/logs for review
- <manual approval gate>            # human clicks "approve" — real safety net
- terraform apply tfplan            # no prompt, applies exactly what was reviewed
```

For fully unattended automation (e.g., a scheduled job with no human in the loop), `-auto-approve` on a freshly generated plan is common — but only for non-destructive, well-tested stacks. Never `-auto-approve` blindly on infrastructure where a bad plan could delete something important.

---

#### Q: I ran `terraform destroy` and got: "Resource aws_s3_bucket.tf_state has lifecycle.prevent_destroy set, but the plan calls for this resource to be destroyed." What does this mean and how do I fix it?

**A:** This is Terraform's safety guard working as intended — `prevent_destroy` is a deliberate tripwire, most commonly placed on state-storage resources (like `aws_s3_bucket.tf_state`) specifically so a stray `terraform destroy` can't wipe out something catastrophic to recover from. If this bucket holds your Terraform state file, destroying it means losing the record of everything Terraform manages — a worse problem than losing the actual infra, since without state Terraform can't cleanly manage or destroy anything else either.

Two ways to proceed:

**Option 1: Temporarily remove/comment out `prevent_destroy` (recommended)**

Find the resource block:
```hcl
resource "aws_s3_bucket" "tf_state" {
  bucket = "..."

  lifecycle {
    prevent_destroy = true
  }
}
```
Comment out or delete the `lifecycle` block, apply the config change first, then destroy:
```bash
terraform apply      # updates resource metadata to remove the guard
terraform destroy    # now succeeds
```
Afterward, if you keep using this bucket pattern elsewhere, restore `prevent_destroy = true` — don't leave it permanently disabled.

**Option 2: Scope the destroy around it with `-target`**
```bash
terraform destroy -target=aws_s3_bucket.other_resource
```
This avoids touching `tf_state` at all — the better choice if the state bucket destruction wasn't actually intended.

Production-grade take: `prevent_destroy` is exactly the right pattern for state buckets, RDS databases, KMS keys — anything where accidental deletion is unrecoverable or catastrophic. Removing it to force a destroy should go through code review (a PR), not be done ad hoc on the command line, since it signals something hard to undo is about to happen.

---

#### Q: I want to use an S3 backend for my state file going forward. Is this config correct?
```hcl
terraform {
  backend "s3" {
    bucket = "myorg-handson-tfstate"
    key = "dev/terraform.tfstate"
    region = "ap-south-1"
    dynamodb_table = "myorg-handson-tfstate-lock"
    encrypt = true
  }
}
```

**A:** Yes, the syntax is correct and will work. A few things to know before relying on it:

1. The bucket and DynamoDB table must already exist before `terraform init` — this backend config can't create its own storage (chicken-and-egg problem). These are typically provisioned once, manually or via a separate bootstrap Terraform run with local state, then never touched again.
2. DynamoDB table needs a specific schema: partition key named `LockID` (type String).
   ```bash
   aws dynamodb create-table \
     --table-name myorg-handson-tfstate-lock \
     --attribute-definitions AttributeName=LockID,AttributeType=S \
     --key-schema AttributeName=LockID,KeyType=HASH \
     --billing-mode PAY_PER_REQUEST
   ```
3. `dynamodb_table` for locking is the older pattern. On Terraform ≥1.10, native S3 locking via `use_lockfile = true` is now recommended (uses S3 conditional writes, no DynamoDB table needed). Worth checking `terraform version` and switching if current.
4. Enable bucket versioning on `myorg-handson-tfstate` — the safety net if state ever gets corrupted or wrongly overwritten:
   ```bash
   aws s3api put-bucket-versioning --bucket myorg-handson-tfstate --versioning-configuration Status=Enabled
   ```
5. Block public access on the bucket — state files often contain secrets in plaintext (DB passwords, keys) depending on your resources.

---

#### Q: What's the best format/layout for managing multiple state files as I add more environments and components?

**A:** Core principle: one state file per deployable unit, scoped by both environment and component. This limits blast radius — a mistake in `dev/networking` can't touch `prod/database`.

Recommended layout — separate root modules + key convention:
```
infra/
├── modules/                     # reusable modules, no state, no backend
│   ├── vpc/
│   ├── s3/
│   └── ec2/
├── environments/
│   ├── dev/
│   │   ├── networking/
│   │   │   ├── main.tf
│   │   │   └── backend.tf       # key = "dev/networking/terraform.tfstate"
│   │   ├── compute/
│   │   │   └── backend.tf       # key = "dev/compute/terraform.tfstate"
│   │   └── database/
│   │       └── backend.tf       # key = "dev/database/terraform.tfstate"
│   ├── staging/
│   │   └── ... (same structure)
│   └── prod/
│       └── ... (same structure)
```

Key naming convention: `{env}/{component}/terraform.tfstate` — extend the pattern already started (`dev/terraform.tfstate`) per component as the stack grows:
```
dev/networking/terraform.tfstate
dev/compute/terraform.tfstate
dev/database/terraform.tfstate
staging/networking/terraform.tfstate
prod/networking/terraform.tfstate
```

**Why separate directories over Terraform workspaces:** workspaces (`terraform workspace new prod`) share the same `.tf` code across environments, which sounds efficient but is a common production pitfall — a variable typo or missing conditional can apply prod-sized changes to what you thought was dev, or vice versa. Separate directories (or separate repos) with distinct backend configs force explicit, reviewable separation. Most production teams avoid workspaces for env separation and reserve them for short-lived feature-branch sandboxes instead.

**Why separate by component too:** if networking, compute, and database all live in one state file, a `terraform apply` on a small compute change still re-evaluates the entire state — larger blast radius, slower plans, and one broken resource can block applies to unrelated resources. Splitting by component is how teams scale Terraform without plans taking minutes and becoming risky to review.

**At scale — Terragrunt:** if `backend.tf` blocks get copy-pasted across a growing `environments/` tree, Terragrunt (a thin wrapper around Terraform) lets you define the backend config once and generate it per-directory via templating — the DRY version of doing it manually. Worth knowing about, not needed at the current learning stage.

For now: extend the existing convention to `dev/{component}/terraform.tfstate`, and apply the same `environments/dev/`, `environments/staging/`, `environments/prod/` directory split so the habit is already correct when a second environment is added.

---

#### Q: Do I need to execute terraform commands from the location where main.tf exists, or can I give a path to the main.tf file instead?

**A:** Terraform commands (`init`, `plan`, `apply`) always operate on the current working directory — there's no `-f` or path flag to point at a specific file like `terraform apply main.tf`. You must `cd` into the directory containing your `.tf` files first:
```bash
cd path-to-workspace/terraform-aws-handson-labs/day-1-lab/environments/dev/networking
terraform init
terraform plan
terraform apply
```
Terraform calls this directory the **root module** — it reads and merges every `.tf` file in that directory (not recursively into subdirectories) as one combined configuration.

If you want to run it from elsewhere without `cd`-ing, use `-chdir` (the actual "give it a path" option — useful in scripts/CI where you don't want to change the shell's working directory):
```bash
terraform -chdir=path-to-workspace/terraform-aws-handson-labs/day-1-lab/environments/dev/networking init
terraform -chdir=path-to-workspace/terraform-aws-handson-labs/day-1-lab/environments/dev/networking apply
```
Note: `-chdir` must come before the subcommand, and it still means "treat this whole directory as the root module," not "run against this one file."

---

#### Q: Is it mandatory to name the resource file main.tf?

**A:** No — `main.tf` is pure convention, not a requirement. Terraform loads every file ending in `.tf` (or `.tf.json`) in the directory and merges them into one configuration, regardless of name. You could name it `bucket.tf`, `s3.tf`, `whatever.tf` — functionally identical.

That said, the convention exists for readability and most teams follow it:
- `main.tf` — primary resources
- `variables.tf` — input variable declarations
- `outputs.tf` — output values
- `providers.tf` or `versions.tf` — provider/version constraints
- `backend.tf` — backend config

This split is purely for human readability — Terraform doesn't care, but following it makes config predictable to anyone else (or future-you) opening the directory.

---

#### Q: I got a deprecation warning telling me to replace `dynamodb_table` with `use_lockfile = true` in backend.tf. After making that change, `terraform init` throws: "Backend configuration changed... use -migrate-state or -reconfigure." What's the difference between these two flags, and what's the impact on my state, config, and deployed resources?

**A:** What each flag actually does:

**`terraform init -migrate-state`**
Copies your existing state data from the old backend configuration to the new one. This exists for cases where the state's actual location changes — e.g., moving from local state to S3, changing which bucket/key it lives in, or switching backend types entirely (local → S3, S3 → Terraform Cloud). Terraform reads state from the old config, writes it to the new config, and only then treats the new config as authoritative.

**`terraform init -reconfigure`**
Discards the previous backend configuration and just starts using the new config as-is — no state copying happens. Terraform assumes the state is already in the right place; it's just updating its own local record of "what backend settings am I supposed to use."

**Which one applies when only `dynamodb_table` → `use_lockfile` changes:**
`bucket`, `key`, and `region` are unchanged — the state file is still the exact same S3 object it always was. Only the locking mechanism changed (DynamoDB item → S3 conditional-write lockfile). Since the state's physical location didn't move, there's nothing to migrate. Use:
```bash
terraform init -reconfigure
```
Using `-migrate-state` instead would try to copy state from the S3 location to the same S3 location — likely harmless since source = destination, but it's the semantically wrong tool and triggers a needless interactive confirmation about copying state.

**Impact on existing state / config / deployed resources:**
- **State file:** untouched. Same S3 object, same content, same version history. `-reconfigure` doesn't read or write the state's contents — it only updates Terraform's local cache of backend settings (in `.terraform/terraform.tfstate`, a small local pointer file, not the real state).
- **Deployed resources:** completely unaffected. Backend config changes are purely about how Terraform tracks/locks state, never about the actual infrastructure it manages.
- **Locking behavior going forward:** instead of writing a lock item to the DynamoDB table, Terraform creates a `.tflock` object alongside the state file in S3 (e.g. `dev/networking/terraform.tfstate.tflock`) using S3's conditional-write feature for mutual exclusion.
- **The DynamoDB table itself:** not deleted automatically, and shouldn't be yet if other environments (compute, database, prod/test) still reference `dynamodb_table` in their own `backend.tf`. Migrate each one the same way, run `-reconfigure` in each directory, and only delete the DynamoDB table once nothing references it anymore.

After running it:
```bash
terraform init -reconfigure
terraform plan
```
Plan should show no changes (assuming nothing else drifted) — confirmation the switch was purely cosmetic to Terraform's locking mechanism and didn't disturb anything real.

---

## Day 2 — Modules, Versioning & Design

#### Q: After adding a `version = ">= 5.0, < 6.0"` constraint on the AWS provider and running `terraform init`, I got an error about a locked provider version not matching the constraint. What does this mean and how do I fix it?

The error:
```
Error: Failed to query available provider packages
Could not retrieve the list of available versions for provider hashicorp/aws: locked provider
registry.terraform.io/hashicorp/aws 6.58.0 does not match configured version constraint >= 4.66.0, >= 5.0.0, <
6.0.0; must use terraform init -upgrade to allow selection of new versions
```

**A:** This is Terraform refusing to silently violate its own lock file — a safety behavior, not a bug.

`.terraform.lock.hcl` had already recorded AWS provider `6.58.0` as the exact version to use (from an earlier `init` that ran before any `< 6.0` constraint existed). A plain `terraform init` always tries to **reuse the locked version first** without re-resolving constraints — it does not automatically drop a version just because you tightened a constraint in `versions.tf` afterward. So it hit a contradiction: lock file says "use 6.58.0", new config says "must be < 6.0" — and Terraform stops rather than guessing which one wins.

`terraform init -upgrade` is the flag that tells Terraform "re-resolve provider versions from scratch, ignore what's currently locked, pick the best version satisfying the *current* constraints, and rewrite the lock file to match." Without `-upgrade`, `init` only ever adds to or reuses the lock file — it never revisits an existing pin.

Fix:
```bash
terraform init -upgrade
```
This re-resolves to the newest version satisfying `>= 5.0, < 6.0` (e.g. `5.100.0`, matching what's already locked in `networking/`), rewrites `.terraform.lock.hcl` accordingly, and re-downloads the matching provider binary. Follow with `terraform plan` to confirm the `cpu_core_count` / `cpu_threads_per_core` / `block_duration_minutes` "Unsupported argument" errors are gone, since those were symptoms of the module's v5-era resource schema being evaluated against an already-installed v6 provider.

General rule going forward: any time you tighten/change a provider or module `version` constraint in `.tf` files, assume you'll need `-upgrade` on the next `init` if a lock file already exists — a bare `init` is for *first-time* setup or picking up new modules, not for re-resolving versions you've already locked once.

---

#### Q: I added `outputs.tf` inside my `modules/ec2/` module (`instance_id`, `private_ip`), but after `terraform apply` I don't see them printed in the console. Where can I see the output?

**A:** Outputs are scoped to the module that declares them — only outputs declared in the **root module** (the directory you actually run `apply` from) get printed after `apply`. A child module's outputs aren't automatically bubbled up; they exist internally (readable in state) but nothing surfaces them unless the root explicitly re-exposes them.

The chain that was missing:
```
modules/ec2/outputs.tf        →  instance_id, private_ip     (declared in the child module)
environments/.../main.tf       →  module "ec2_instance_single-az" { ... }   (root — calls the child, but had no outputs.tf of its own)
```
Nothing in the root was pointing at the child's outputs, so Terraform had nothing to print.

Fix — add an `outputs.tf` at the root (same directory as `main.tf`) that passes them through:
```hcl
output "instance_id" {
  value       = module.ec2_instance_single-az.instance_id
  description = "ID of the EC2 instance"
}

output "private_ip" {
  value       = module.ec2_instance_single-az.private_ip
  description = "Private IP of the EC2 instance"
}
```
Key detail: reference it as `module.<root's module block name>.<output_name>` — i.e. the name used in the root's `module "..." { }` block (`ec2_instance_single-az` here), not the internal module name used inside the wrapper (`ec2_instance`).

After adding this, run `terraform apply` again — `plan` alone won't print outputs, only `apply` does. Existing outputs (already applied) can also be viewed anytime without re-applying:
```bash
terraform output                  # all root outputs
terraform output instance_id      # a single output
terraform output -json            # machine-readable, useful for scripting
```

Why this matters beyond cosmetics: this exact pass-through pattern is how state gets chained between components later (e.g. Day 5+, `networking` outputs `vpc_id` and `computing` needs it as an input) — an output only "exists" for consumption outside its own module if it's threaded all the way up to root, or read across separate root modules' state via `terraform_remote_state` / data sources.

---

#### Q: How do I finish the Day 2 lab step of publishing `modules/vpc/` to its own git repo and consuming it via a pinned `git::...?ref=v0.1.0` source, instead of the local `../../modules/vpc` path?

**A:** Three parts: publish the module as its own repo, tag a release, then point a consumer module at that tag.

1. **Publish** — pushed the `vpc/` module folder (`variables.tf`, `outputs.tf`, `versions.tf`) to its own repo, `~/projects/workspace/terraform-modules-poc`, with remote `github.developer.myorg.io/myuser/terraform-modules-poc`. The module lives at `vpc/` inside that repo, not at the repo root.

2. **Tag a release:**
   ```bash
   cd ~/projects/workspace/terraform-modules-poc
   git tag v0.1.0
   git push origin v0.1.0
   ```
   Never publish/reference `?ref=main` — an unpinned ref means every consumer's infra silently changes underneath them whenever anyone merges to the module repo. A semver tag is the contract.

3. **Consume** via a throwaway root module (`day-2-lab/environments/dev/networking/main.tf`):
   ```hcl
   module "vpc" {
     source = "git::https://github.developer.myorg.io/myuser/terraform-modules-poc.git//vpc?ref=v0.1.0"

     name                 = "module-in-repo-test"
     azs                  = ["ap-south-1a", "ap-south-1b"]
     private_subnet_cidrs = ["10.0.1.0/24", "10.0.2.0/24"]
     public_subnet_cidrs  = ["10.0.101.0/24", "10.0.102.0/24"]
   }
   ```
   Key detail: the `//vpc` after `.git` is the git-source subdirectory syntax — it tells Terraform "clone the whole repo, but treat `vpc/` inside it as the module root," since the module isn't at the repo's top level. Without it, Terraform would try to load the repo root as the module and fail to find `variables.tf`/`outputs.tf` there.

Running `terraform init` clones the repo at the `v0.1.0` tag into `.terraform/modules/vpc/`. Confirmed the ref actually took by checking `.terraform/modules/modules.json`:
```json
{"Modules":[{"Key":"","Source":"","Dir":"."},{"Key":"vpc","Source":"git::https://github.developer.myorg.io/myuser/terraform-modules-poc.git//vpc?ref=v0.1.0","Dir":".terraform/modules/vpc/vpc"}]}
```

Bonus validation check: passed an intentionally invalid `vpc_cidr = "0.0.0.0"` (not real CIDR notation — missing the `/prefix`) through this git-sourced module and ran `terraform plan`. The module's own `validation` block (`can(cidrhost(var.vpc_cidr, 0))`) correctly rejected it with the custom error message. This confirms `validation` blocks are enforced as part of the module's own compiled logic — they travel with the module wherever it's sourced from (local path, git ref, registry), not just when used locally. A consumer can't bypass a module author's input validation just by pulling it over git instead of a relative path.

---

#### Q: How do I use `terraform-docs` to generate documentation for my module?

**A:** `terraform-docs` reads a module's `.tf` files (variables, outputs, providers, resources, requirements) and renders them into a formatted doc — so the README table can never drift out of sync with the actual code, the way a hand-written README can.

1. **Install it (one-time).** Install under your own user account, into a directory already on your `$PATH` (e.g. `~/.local/bin` or `~/go/bin`) — installing as root or into a root-owned path will make the binary invisible to your normal shell even though the install itself "succeeds":
   ```bash
   mkdir -p ~/.local/bin
   curl -sSLo /tmp/terraform-docs.tar.gz https://github.com/terraform-docs/terraform-docs/releases/download/v0.19.0/terraform-docs-v0.19.0-linux-amd64.tar.gz
   tar -xzf /tmp/terraform-docs.tar.gz -C /tmp
   mv /tmp/terraform-docs ~/.local/bin/
   which terraform-docs   # confirms it resolves
   ```
   (Alternative: `go install github.com/terraform-docs/terraform-docs@v0.19.0`, which lands in `~/go/bin`.)

2. **Generate the docs**, pointing it at the module directory (`.` if you're already inside it, or a path):
   ```bash
   cd path/to/modules/vpc
   terraform-docs markdown . > README.md
   ```
   Other output formats are available too — `terraform-docs json .`, `terraform-docs pretty .`, `terraform-docs table .` — `markdown` is the common choice since it renders directly on GitHub/GitLab.

3. **What it produces:** sections for Requirements (Terraform/provider version constraints from `versions.tf`), Providers, Modules, Resources, Inputs (every `variable` block — name, description, type, default, required/optional derived automatically), and Outputs (every `output` block). Sections legitimately show "No resources" / "No providers" if the module doesn't declare any yet — e.g. a contract-only module with just `variables.tf`/`outputs.tf` and no `main.tf` resources.

4. **Keeping it in sync:** re-run the same command any time `variables.tf`/`outputs.tf`/`versions.tf` change. In CI for a shared module, a common pattern is to fail the pipeline if `README.md` differs from what `terraform-docs` would regenerate — enforced via a pre-commit hook or a CI diff-check step — so the docs can never silently go stale.

---

## Day 3 — State File Deep Dive

#### Q: What does `terraform show` actually do, and how does it help when analyzing infrastructure?

**A:** `terraform show` reads and renders the **current state** — either the latest applied state (no args) or a saved plan file (`terraform show plan.out`). With a remote backend (S3, in this setup), it doesn't read anything from the local working directory as its source of truth — it fetches the real state object fresh from the backend on every invocation, using whatever backend config and AWS credentials are currently resolved. Plain `terraform show` renders it human-readable; `terraform show -json` renders the same data as a stable, scriptable JSON schema (documented, versioned via `"format_version"`) meant for tooling — e.g., feeding into policy checks, diffing, or custom reporting, instead of parsing HCL-style console output.

A common point of confusion: **the local `.terraform/terraform.tfstate` file is not the data `terraform show` displays.** That local file is only a small backend-config pointer — bucket, key, region, a config hash — so Terraform knows *where* to fetch state from. It holds none of the actual resource content. Confirmed this directly: inspected `.terraform/terraform.tfstate` in `computing/` and every field in it was backend connection settings, nothing resource-related.

What the output tells you, and how to read it:
- No `"values"` key (or, for plain `show`, literally nothing printed) → the fetched state is valid and reachable, but currently tracks **zero resources**. This is the correct output after a `terraform destroy` — destroy removes each resource's entry from state but does not delete the state object itself; it rewrites it to a valid, empty state. Confirmed this by checking `aws s3api head-object` on the S3 state object after an apply+destroy cycle: `ContentLength` was 181 bytes — the size of a minimal empty state (`resources: []`), not an error or missing file.
- A `"values"` key present, with `root_module.resources` populated → real tracked infrastructure. Each resource entry includes its type, provider, and every attribute Terraform knows about it as of the last refresh/apply — this is what makes `-json` output useful for analysis: you can grep/jq for a specific attribute (e.g., an instance ID or ARN) without needing AWS API access, since it's already captured in state.
- `terraform show` failing outright (e.g., a permissions/network error reaching the backend) is a different failure mode entirely from an empty-but-valid state — don't conflate "command errored" with "command succeeded and reported nothing," since they point to opposite root causes (backend/credentials problem vs. genuinely nothing deployed).

Practical use in analysis: `terraform show -json | jq` is a fast way to answer "what does Terraform currently believe exists, and with what exact attribute values" without touching the cloud provider's own console/CLI — useful for drift investigation, auditing what's under management, or scripting a report across many state files/environments. It reflects only what's *in state*, though — if something was created manually outside Terraform, `show` won't know about it until a `refresh`/`plan` reconciles state against the real provider.

---

#### Q: I wrote an `import` block to bring an existing S3 bucket (`tf-import-test-bucket-ssn`) under management, but it was rejected. What was wrong, and what's the correct usage?

**A:** The block used `bucket = "tf-import-test-bucket-ssn"` as an argument inside `import {}`. An `import` block only accepts two arguments: `to` (the resource address in your HCL) and `id` (the provider-specific identifier of the real-world object). `bucket` isn't a valid argument there — that's a schema attribute of the `aws_s3_bucket` *resource*, not of the `import` meta-block. There was also a mismatch in the resource block itself: it was commented out and named `aws_s3_bucket.poc-bucket`, which doesn't match the `to = aws_s3_bucket.this` address the import block was targeting anyway — the local name after the resource type must match exactly on both sides.

Corrected `main.tf`:
```hcl
resource "aws_s3_bucket" "this" {
  bucket = "tf-import-test-bucket-ssn"
}

import {
  to = aws_s3_bucket.this
  id = "tf-import-test-bucket-ssn"
}
```
For `aws_s3_bucket`, the import `id` is simply the bucket name — that's how AWS uniquely identifies it, no ARN needed.

How the workflow differs from a "normal" resource: with the `import` block present, `terraform plan` doesn't propose a `create` action for `aws_s3_bucket.this` — it proposes an `import`, and in the same pass diffs the real bucket's current attributes against whatever the `resource` block declares. Any attribute the real bucket has that your HCL didn't declare (versioning, default encryption, lifecycle rules, ACLs, etc.) shows up as a planned change, because plan reconciles import + config drift together in one step. If your hand-written `resource` block is incomplete, you'll see "changes" even though nothing about the real bucket needs to change — the fix is to correct the HCL, not to apply blindly.

A faster, less error-prone alternative to hand-writing the resource block from memory: `terraform plan -generate-config-out=generated_s3.tf` — Terraform inspects the real bucket via the provider API and writes a `generated_s3.tf` with every attribute it detected, which you then review/clean up instead of guessing. This is the 1.5+ declarative-import workflow the curriculum's Day 3 material calls out as the modern preferred approach over bare `terraform import <address> <id>`.

Caveat learned the hard way: `-generate-config-out` only fires for a **genuinely new** import — an address with an `import {}` block, no matching `resource` block in config, and **no existing state entry**. Once the address is already in state (e.g. after the `apply` above already ran), Terraform ignores the `import` block entirely on subsequent plans and instead sees an orphaned state entry with no matching config, so it plans a **destroy** — nothing gets generated because there's nothing left to "discover." To retry the generate-config workflow on the same resource, you have to make Terraform forget it first without touching the real bucket: `terraform state rm aws_s3_bucket.this`, confirm it's gone via `terraform state list`, keep only the `import {}` block in `main.tf` (no `resource` block), and re-run `terraform plan -generate-config-out=generated_s3.tf` — only then does it actually query the provider and write the file.

Once `terraform plan` shows the import with zero additional changes, `terraform apply` finalizes it — this only ever writes to *state*; it never creates or modifies the real bucket. Convention is to delete the `import` block after a successful apply, since it's a one-time operation — leaving it in place means Terraform re-evaluates an import that's already done on every subsequent plan.

---

## Day 4 — Credential Management & Security

#### Q: Day 4 hands-on — Credential Management & Security. Walk through the exercise: OIDC federation for GitHub Actions, reading a secret from Secrets Manager, and proving `sensitive = true` doesn't encrypt state.

**A:** Two root modules under `day-4-lab/environments/dev/`, both on the existing `myorg-handson-tfstate` S3 backend (ap-south-1), each with its own state key so they don't collide with Day 1-3 work.

### Part 1 — `oidc-iam/` (exercise steps 1-2): OIDC provider + scoped IAM role

`versions.tf`
```hcl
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

`backend.tf`
```hcl
terraform {
  backend "s3" {
    bucket       = "myorg-handson-tfstate"
    key          = "dev/security/oidc-iam/terraform.tfstate"
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true
  }
}
```

`variables.tf`
```hcl
variable "github_repo_slug" {
  description = "GitHub repo allowed to assume this role, e.g. \"myuser/terraform-modules-poc\""
  type        = string
}

variable "github_branch" {
  description = "Branch allowed to assume the role"
  type        = string
  default     = "main"
}
```

`main.tf`
```hcl
resource "aws_iam_openid_connect_provider" "github" {
  url             = "https://token.actions.githubusercontent.com"
  client_id_list  = ["sts.amazonaws.com"]
  thumbprint_list = ["6938fd4d98bab03faadb97b34396831e3780aea1"]
}

data "aws_iam_policy_document" "github_trust" {
  statement {
    effect  = "Allow"
    actions = ["sts:AssumeRoleWithWebIdentity"]

    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }

    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }

    # restricts WHICH repo/branch can assume this role — without this,
    # any repo trusting this OIDC provider could assume it
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = ["repo:${var.github_repo_slug}:ref:refs/heads/${var.github_branch}"]
    }
  }
}

resource "aws_iam_role" "github_actions_terraform" {
  name                 = "github-actions-terraform-handson"
  assume_role_policy   = data.aws_iam_policy_document.github_trust.json
  max_session_duration = 3600
}

resource "aws_iam_role_policy" "terraform_scoped" {
  name = "terraform-handson-scope"
  role = aws_iam_role.github_actions_terraform.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["sts:GetCallerIdentity"]
        Resource = "*"
      }
    ]
  })
}
```
Policy scoped to just `sts:GetCallerIdentity` — enough to prove the role assumption works end-to-end from CI without granting real provisioning permissions in a sandbox account.

`outputs.tf`
```hcl
output "role_arn" {
  value = aws_iam_role.github_actions_terraform.arn
}
```

Commands:
```bash
cd day-4-lab/environments/dev/oidc-iam
terraform init
terraform plan  -var="github_repo_slug=myuser/terraform-modules-poc"
terraform apply -var="github_repo_slug=myuser/terraform-modules-poc"
```

Bug hit along the way: first plan failed with `Error: Reference to undeclared resource` on `aws_iam_role.github_actions_terraform` from both the `aws_iam_role_policy` and the output. Root cause — the `resource "aws_iam_role" "github_actions_terraform"` block itself had been skipped entirely when copying the file; only the OIDC provider and the role *policy* (which referenced the never-declared role) were present. Also missing at the same time: the second `condition` block (the `StringLike` repo/branch restriction) inside `data "aws_iam_policy_document"` — without it the trust policy would have accepted a token from *any* GitHub repo, not just the intended one. Fixed by inserting the missing `aws_iam_role` resource between the `data` block and the `aws_iam_role_policy` block, and adding the missing `condition` block — `terraform plan` resolved cleanly after both were in place.

GitHub Actions side (throwaway repo, `.github/workflows/terraform-oidc-check.yml`):
```yaml
permissions:
  id-token: write
  contents: read

on: workflow_dispatch

jobs:
  verify-oidc:
    runs-on: ubuntu-latest
    steps:
      - uses: aws-actions/configure-aws-credentials@v4
        with:
          role-to-assume: <role_arn output from terraform apply>
          aws-region: ap-south-1
      - run: aws sts get-caller-identity
```
Triggered manually via `workflow_dispatch`; job's `aws sts get-caller-identity` showed the assumed role's ARN, confirming OIDC federation worked with zero AWS secrets stored in the repo.

### Part 2 — `secrets-demo/` (exercise steps 3-4): Secrets Manager data source + `sensitive` vs state plaintext

`versions.tf` — identical to `oidc-iam/versions.tf`.

`backend.tf`
```hcl
terraform {
  backend "s3" {
    bucket       = "myorg-handson-tfstate"
    key          = "dev/security/secrets-demo/terraform.tfstate"
    region       = "ap-south-1"
    encrypt      = true
    use_lockfile = true
  }
}
```

`variables.tf`
```hcl
variable "secret_name" {
  description = "Name of the Secrets Manager secret created via AWS CLI before apply"
  type        = string
  default     = "test/tf-secret"
}

variable "db_password" {
  description = "Simulated sensitive input — demonstrates sensitive=true's actual scope"
  type        = string
  sensitive   = true
}
```

`main.tf`
```hcl
data "aws_secretsmanager_secret_version" "demo_secret" {
  secret_id = var.secret_name
}

# Cheap, real resource that consumes a sensitive value — lets you inspect
# how it lands in state, without provisioning something like RDS.
resource "aws_ssm_parameter" "app_secret" {
  name  = "/handson/day4/app-secret"
  type  = "SecureString"
  value = var.db_password
}
```

`outputs.tf`
```hcl
output "fetched_secret_value" {
  value     = data.aws_secretsmanager_secret_version.demo_secret.secret_string
  sensitive = true
}

output "connection_string" {
  value     = "user:${var.db_password}@ssm-param:${aws_ssm_parameter.app_secret.name}"
  sensitive = true
}
```

Commands:
```bash
# step 3 — create the secret first, outside Terraform
aws secretsmanager create-secret --name test/tf-secret --secret-string "hello" --region ap-south-1

cd day-4-lab/environments/dev/secrets-demo
terraform init

# step 3 — confirm the data source resolves the pre-created secret
terraform plan -var="db_password=SuperSecret123!"

# step 4 — apply; both outputs print as (sensitive value) in console output
terraform apply -var="db_password=SuperSecret123!"

terraform show   # still (sensitive value) for both — see below on why
```

Cleanup:
```bash
terraform destroy -var="db_password=SuperSecret123!"
aws secretsmanager delete-secret --secret-id test/tf-secret --force-delete-without-recovery --region ap-south-1
```

**Where to see the actual values in the AWS console:**
- Secrets Manager → Secrets → `test/tf-secret` → "Retrieve secret value" — the secret Terraform only *read*, never created.
- Systems Manager → Parameter Store → `/handson/day4/app-secret` → "Show decrypted value" — the `aws_ssm_parameter` resource Terraform actually created (needs `kms:Decrypt` on the parameter's key).

**Why `terraform show` still redacted `secret_string` and `value` as `(sensitive value)` even against raw state — this looked like a contradiction at first:** two independent redaction mechanisms stack here. (1) The `output` blocks are marked `sensitive = true`, so Terraform core redacts them in *human-formatted* CLI output — `plan`/`apply`/`show`/`output` text mode. (2) The AWS provider's own schema marks `aws_ssm_parameter.value` as a sensitive attribute (because it's a SecureString), independent of anything declared in this config — the provider itself tells Terraform to redact that attribute whenever rendering human-formatted output. Both are display-layer redactions only; the underlying state file (JSON) still holds the plaintext regardless. To actually see the plaintext, bypass human-formatted display:
```bash
terraform output -raw connection_string
terraform output -raw fetched_secret_value

terraform show -json | jq '.values.root_module'   # -json is unredacted, meant for tooling

# ultimate proof — read the raw state object straight from S3, no Terraform CLI involved at all
aws s3 cp s3://myorg-handson-tfstate/dev/security/secrets-demo/terraform.tfstate - | jq
```
The S3 pull shows `SuperSecret123!` in plain JSON — confirming `sensitive = true` (and the provider's own attribute-level sensitivity flag) only ever redact *display*, never storage. The real protection is backend encryption (S3 SSE here) plus tight IAM access to the state bucket — never the `sensitive` flag itself.

**Secrets Manager vs. Parameter Store (SecureString) — when each gets precedence**, a question that came up while doing this exercise:
- **Secrets Manager:** built-in automatic rotation (native RDS/Redshift/DocumentDB integration), cross-region/cross-account replication, per-secret resource policies, versioning with staging labels (`AWSCURRENT`/`AWSPENDING`/`AWSPREVIOUS`), 64 KB limit, always KMS-encrypted, ~$0.40/secret/month. Use for credentials that need lifecycle management — DB passwords, third-party API keys, anything that rotates.
- **Parameter Store:** free at standard tier (advanced tier $0.05/param/month), hierarchical paths good for mixing config + secrets (`/app/prod/db/password`, `/app/prod/db/host`), IAM-only access control, no native rotation, only encrypted if type is explicitly `SecureString` (`String`/`StringList` are plaintext), 4 KB standard / 8 KB advanced. Use for general app configuration that happens to include a sensitive value, at scale, where cost and hierarchical organization matter more than built-in rotation.
- **Interview framing:** *"Secrets Manager for anything that rotates or needs cross-account replication — native RDS integration is the killer feature. Parameter Store SecureString for general configuration that happens to be sensitive, where free/cheap standard tier and hierarchical paths matter more than rotation."*

---

## Repo Maintenance

#### Q: This repo's folder size was showing ~1.5GB (later measured at 7.5GB) when it should be a few MB of `.tf`/`.md` source. What was taking up the space, and how do I fix it and stop it from happening again?

**A:** Every root module (`day-1-lab/environments/dev/networking/`, `day-2-lab/environments/dev/compute/`, etc.) had its own `.terraform/providers/` directory from running `terraform init` there. The AWS provider is a single large statically-linked Go binary — it embeds schema/logic for every AWS resource type Terraform supports, so it's genuinely ~675MB uncompressed per copy. With no shared cache configured, Terraform downloads and stores a **separate full copy of that binary for every module that ran `init`**, instead of reusing one. This repo has 10 such modules, so 10 × ~675MB ≈ 6.9GB — almost the entire repo size — sitting in `.terraform/` cache directories that aren't even part of the actual Terraform configuration.

Confirmed via `du -sh --max-depth=1` drilling into each `.terraform/providers/registry.terraform.io/hashicorp/aws/<version>/` — same provider version, same file size, duplicated once per module.

**Immediate fix — delete the cache, not the config:**
```bash
cd terraform-aws-handson-labs
find . -type d -name ".terraform" -exec rm -rf {} +
find . -name ".terraform.lock.hcl" -delete
find . -name "tfplan" -delete
find . -name "terraform.tfstate.backup" -delete
```
This is 100% safe — `.terraform/`, `.terraform.lock.hcl`, and plan files are all regenerated by `terraform init`/`plan` on demand; none of it is the actual module source. Dropped this repo from 7.5GB to 584KB.

**One caveat hit while doing this cleanup**: don't blanket-delete `*.tfstate` files repo-wide. `day-1-lab/bootstrapping/terraform.tfstate` is real, live local state — bootstrapping deliberately has no S3 backend (chicken-and-egg: it's the module that *creates* the S3 bucket + DynamoDB table every other module's backend depends on), so that one `.tfstate` file is the only record Terraform has of those two real AWS resources. Deleting it would orphan the bucket/table from Terraform management entirely, with no clean way to re-import without extra `terraform import` work. Only clean up `.terraform/` cache dirs and lock/plan files — never sweep `*.tfstate` indiscriminately.

**Long-term fix — shared provider plugin cache**, so no module ever downloads its own private copy again. Two steps:

1. Create the cache directory (once, anywhere on the machine — not inside this repo):
   ```bash
   mkdir -p ~/.terraform.d/plugin-cache
   ```

2. Create `~/.terraformrc` (Terraform's global CLI config file, read on every `terraform` invocation regardless of which directory you're in) pointing at it:
   ```hcl
   plugin_cache_dir = "$HOME/.terraform.d/plugin-cache"
   ```

With this in place, `terraform init` in any module — in this repo or any future Terraform project — first checks `~/.terraform.d/plugin-cache/` for the exact provider+version it needs. First `init` ever run for a given provider version downloads it once into the cache; every subsequent `init` (any module, any repo) links against that same cached copy instead of re-downloading. Concretely: this repo's 10 modules all pin `hashicorp/aws >= 5.0, < 6.0`, so once resolved to a specific version (e.g. `5.100.0`), all 10 share one ~675MB copy instead of ten — the exact 10x duplication that caused the original bloat can't recur as long as `~/.terraformrc` stays in place.

Note: `plugin_cache_dir` only *populates* the cache and links from it — it doesn't retroactively shrink `.terraform.lock.hcl`-pinned installs already on disk, and Terraform still writes a small per-module `.terraform/providers/` entry (a symlink into the cache on most platforms, not a full copy) so `terraform init` remains offline-safe if the cache is later cleared. The lock file (`.terraform.lock.hcl`) itself stays tiny (just recorded checksums/versions, not the binary) and is still per-module by design — that's correct and expected, not something to dedupe.
