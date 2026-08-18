# Day 7 — CI/CD, Policy-as-Code, Versioning Strategy, VS Code Setup & Final Review
**Time budget:** ~90–120 min (final day — worth the extra time) | **Goal:** Tie every previous day together into one coherent "how my team runs Terraform" narrative, plus get your dev environment tuned for real speed.

---

## 1. Concept: A Production Terraform CI/CD Pipeline (full picture)

```yaml
# .github/workflows/terraform.yml
name: Terraform

on:
  pull_request:
    paths: ["environments/**", "modules/**"]
  push:
    branches: [main]
    paths: ["environments/**", "modules/**"]

permissions:
  id-token: write   # OIDC (Day 4)
  contents: read
  pull-requests: write   # to post plan output as a PR comment

jobs:
  validate:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v4
      - uses: hashicorp/setup-terraform@v3
      - run: terraform fmt -check -recursive
      - run: terraform -chdir=environments/dev init -backend=false
      - run: terraform -chdir=environments/dev validate

  security-scan:
    runs-on: ubuntu-latest
    needs: validate
    steps:
      - uses: actions/checkout@v4
      - name: Run Checkov
        uses: bridgecrewio/checkov-action@master
        with:
          directory: environments/
          framework: terraform
          soft_fail: false   # fail the pipeline on policy violations

  plan:
    runs-on: ubuntu-latest
    needs: security-scan
    if: github.event_name == 'pull_request'
    steps:
      - uses: actions/checkout@v4
      - uses: aws-actions/configure-aws-credentials@v4
        with:
          role-to-assume: arn:aws:iam::111111111111:role/github-actions-terraform-apply
          aws-region: eu-central-1
      - uses: hashicorp/setup-terraform@v3
      - run: terraform -chdir=environments/dev init
      - run: terraform -chdir=environments/dev plan -out=tfplan
      - name: Post plan to PR
        uses: actions/github-script@v7
        with:
          script: |
            // truncated plan output posted as a sticky PR comment for review

  apply:
    runs-on: ubuntu-latest
    needs: security-scan
    if: github.ref == 'refs/heads/main' && github.event_name == 'push'
    environment: production   # GitHub Environments = manual approval gate
    steps:
      - uses: actions/checkout@v4
      - uses: aws-actions/configure-aws-credentials@v4
        with:
          role-to-assume: arn:aws:iam::111111111111:role/github-actions-terraform-apply
          aws-region: eu-central-1
      - uses: hashicorp/setup-terraform@v3
      - run: terraform -chdir=environments/dev init
      - run: terraform -chdir=environments/dev apply -auto-approve tfplan
```

### Pipeline design principles worth stating in interviews
- **PR = plan only, merge to main = apply.** Never apply from a PR branch.
- **`environment: production` gate** in GitHub Actions gives you a manual approval step — a human clicks "approve" before `apply` runs against prod, even though the pipeline is otherwise fully automated.
- **Policy scanning runs before plan**, so a non-compliant resource never even gets a real cloud diff generated against it.
- **`fmt -check` and `validate` are cheap and instant** — fail here before spending time/API calls on plan.

---

## 2. Concept: Policy-as-Code (Checkov / OPA / Sentinel)

| Tool | Type | Where it fits |
|---|---|---|
| **Checkov** | Open-source, static analysis of `.tf` files | Easiest to adopt, huge built-in rule set (CIS benchmarks, security best practices), runs pre-plan |
| **OPA / Conftest** | Open-source, policy written in Rego, evaluates `plan.json` | More flexible/custom org rules, evaluates the actual *plan* not just static HCL |
| **Sentinel** | HashiCorp proprietary, Terraform Cloud/Enterprise only | Enterprise-grade, tightly integrated with TFC/TFE run pipeline |

### Example Checkov usage & suppressions
```bash
checkov -d environments/ --framework terraform
```
```hcl
# Suppress a specific finding with justification (never suppress silently)
resource "aws_s3_bucket" "logs" {
  # checkov:skip=CKV_AWS_18:Access logging intentionally disabled on this
  # internal logging bucket itself to avoid a circular logging loop
  bucket = "internal-access-logs"
}
```

### Example OPA/Conftest policy (Rego) — evaluating the plan, not just static HCL
```rego
package main

deny[msg] {
  resource := input.resource_changes[_]
  resource.type == "aws_s3_bucket"
  not resource.change.after.server_side_encryption_configuration
  msg := sprintf("S3 bucket '%s' must have encryption configured", [resource.address])
}
```
```bash
terraform show -json tfplan > plan.json
conftest test plan.json
```

**Interview trap**: *"Why scan the plan JSON with OPA instead of just the raw HCL?"* → Static HCL scanning can miss violations introduced by variable interpolation, module defaults, or conditional logic that only resolves at plan time. Plan-JSON scanning evaluates the *actual resolved values* Terraform will create — catches things static analysis of raw `.tf` files structurally cannot.

---

## 3. Concept: Versioning Strategy — Full Picture (Terraform core, providers, modules)

| Layer | Pin strategy | Example |
|---|---|---|
| Terraform CLI/core | Exact or narrow range in `required_version`, enforced via `.terraform-version` (tfenv) or CI pinned runner version | `required_version = "~> 1.9.0"` |
| Providers | Pessimistic constraint, committed lock file | `version = "~> 5.50"` + commit `.terraform.lock.hcl` |
| Internal modules | Exact semver tag | `?ref=v2.3.1` or `version = "~> 2.3"` |
| Environment config | Branch-based promotion (not version pinned — it's your actual desired state) | `environments/dev`, `environments/prod` as separate directories |

### Upgrade workflow (how enterprises roll out a Terraform/provider version bump safely)
1. Bump version constraint in a feature branch, run `terraform init -upgrade`
2. Review the new `.terraform.lock.hcl` diff (which provider versions actually changed)
3. Run `plan` against **dev first** — a version bump can introduce provider-level plan diffs even with no HCL changes (e.g., a provider schema change altering how an attribute is represented)
4. Promote the same tested version bump through staging → prod, same PR/branch, no re-authoring

---

## 4. VS Code Setup for Faster Terraform Development & Troubleshooting

### Essential extensions
| Extension | Publisher | What it gives you |
|---|---|---|
| **HashiCorp Terraform** | HashiCorp | Official — syntax highlighting, IntelliSense, formatting, real-time `validate`-style diagnostics, module/resource autocomplete |
| **Terraform Doc Snippets** or built-in `terraform-ls` hover | — | Hover docs for resource arguments without leaving the editor |
| **AWS Toolkit** | Amazon | Cross-reference resources against live AWS resources, CloudFormation/Terraform-aware resource explorer |
| **Checkov** | Bridgecrew | Inline security/compliance warnings directly in the editor as you type, same rule set as your CI gate |
| **YAML** | Red Hat | For the Kubernetes manifests / GitHub Actions workflows alongside your Terraform |
| **GitLens** | GitLens | Blame/history inline — useful when tracing who changed a module's default and why |
| **Even Better TOML** | — | If using `tfenv`/`tflint` config files |
| **Error Lens** | — | Surfaces `terraform validate`/linter errors inline instead of only in the Problems panel |

### `settings.json` recommendations
```json
{
  "terraform.experimentalFeatures.validateOnSave": true,
  "terraform.languageServer.enable": true,
  "editor.formatOnSave": true,
  "[terraform]": {
    "editor.defaultFormatter": "hashicorp.terraform",
    "editor.formatOnSave": true
  },
  "[terraform-vars]": {
    "editor.defaultFormatter": "hashicorp.terraform"
  },
  "files.watcherExclude": {
    "**/.terraform/**": true
  }
}
```
`files.watcherExclude` matters at scale — without it, VS Code's file watcher churns through every downloaded provider binary in `.terraform/providers/`, which noticeably slows down large repos.

### CLI companions worth installing alongside VS Code
- **`tflint`** — catches provider-specific issues `terraform validate` doesn't (deprecated arguments, invalid instance types, naming convention rules via a custom ruleset)
- **`tfenv`** — manage multiple Terraform CLI versions per-project (`.terraform-version` file), critical when different repos pin different core versions
- **`terraform-docs`** — auto-generate module README tables (used on Day 2)
- **`infracost`** — inline cost diff in PRs (`infracost diff`) — shows the $/month delta of a plan before it's approved; increasingly expected in FinOps-conscious enterprises

---

## 5. Hands-On Exercise (do today)

1. Wire up the CI pipeline skeleton above (validate → security-scan → plan/apply) against your Day 5/6 VPC+EKS repo, using the OIDC role from Day 4
2. Install Checkov locally, run it against your VPC module, and fix (or justify-and-suppress) at least one real finding it surfaces
3. Install the recommended VS Code extensions + settings.json above; open your VPC module and confirm format-on-save and inline validation are working
4. Run `tflint` against your module and compare its findings to Checkov's — note they catch different classes of issues
5. If you have time: install `infracost`, run `infracost diff` against your Day 5 VPC plan, see the monthly cost delta output format — this is an increasingly common "have you used this" interview question at enterprises with FinOps maturity

---

## 6. Consolidated Best Practices — Full 7-Day Summary

- [ ] Remote state, encrypted, versioned, locked (Day 1)
- [ ] One state file per environment × per component, not one monolith (Day 1, 3)
- [ ] Modules: single responsibility, validated inputs, semver-pinned, `for_each` over `count` (Day 2)
- [ ] State surgery via `state mv`/`import`/`rm`, never hand-edit JSON (Day 3)
- [ ] Zero long-lived credentials — OIDC for CI, SSO+AssumeRole for humans (Day 4)
- [ ] Secrets pulled from Secrets Manager/Vault, never hardcoded; understand `sensitive` ≠ encrypted (Day 4)
- [ ] Production VPC: 3 AZs, public/private split, NAT per-AZ, flow logs, EKS discovery tags (Day 5)
- [ ] EKS: private-subnet nodes, KMS-encrypted secrets, IRSA scoped per namespace/SA, Access Entries over ConfigMap (Day 6)
- [ ] CI/CD: plan-on-PR/apply-on-merge, manual approval gate for prod, policy-as-code before plan (Day 7)
- [ ] VS Code + tflint + Checkov + infracost for fast local feedback matching CI (Day 7)

---

## 7. Final Interview Questions — Day 7 (CI/CD & Strategy)

1. **Q: Describe your ideal Terraform CI/CD pipeline end to end.**
   *Model answer:* Format/validate → policy-as-code scan (Checkov/OPA) → plan on PR (posted as a comment for review) → merge to main triggers apply, gated by a manual approval environment for production, using OIDC-federated credentials throughout, applying the exact saved plan artifact that was reviewed.

2. **Q: How do you prevent a bad Terraform change from ever reaching production?**
   *Model answer:* Layered gates: `fmt`/`validate` catch syntax issues instantly; policy-as-code catches security/compliance violations before a cloud diff is even generated; human-reviewed plan output on the PR catches logical/business issues; manual approval gate on the prod environment is the final human checkpoint before `apply` runs.

3. **Q: What's the difference between Checkov and OPA/Conftest, and would you use both?**
   *Model answer:* Checkov statically analyzes `.tf` source for known misconfiguration patterns (broad built-in rule library, fast to adopt). OPA/Conftest evaluates the *resolved plan JSON*, letting you write custom org-specific policies against actual values Terraform will create — catching things variable interpolation/module defaults could hide from static analysis. Many enterprises run both: Checkov for broad best-practice coverage, OPA for custom organizational rules.

4. **Q: How do you safely upgrade the Terraform or AWS provider version across dozens of environments?**
   *Model answer:* Bump the constraint in a branch, `init -upgrade`, review the lock file diff, test against dev first (a provider bump alone can produce plan diffs even without HCL changes), then promote the same tested version through staging → prod via the normal PR/branch promotion flow — never bump prod's version independently or first.

5. **Q: What VS Code / local tooling do you use to catch issues before they even reach CI?**
   *Model answer:* HashiCorp's official Terraform extension for real-time validation/formatting, Checkov extension for inline security findings matching the CI gate exactly, `tflint` for provider-specific linting `validate` doesn't cover, and `infracost` for cost-impact visibility on a plan before it's even committed.

---

## 8. Final One-liners (use across multiple interview answers)

> *"Every stage of our pipeline mirrors what I can run locally — the same Checkov ruleset in my VS Code extension runs in CI, so I catch policy violations before I even open a PR, not after."*

> *"We never apply from a PR branch — plan is for review, apply only happens from main behind a manual approval gate, using the exact plan artifact that was reviewed, so there's no gap between what a human approved and what actually executes."*

---

## 9. Suggested 5–7 Day Pacing (if you need to compress)

If you only have **5 days**, merge as follows:
- Day 1: Fundamentals + Remote State (as-is)
- Day 2: Modules (as-is)
- Day 3: State Deep Dive + Credential Management (combine Day 3 + Day 4, skip some depth on Vault)
- Day 4: VPC hands-on (as-is, Day 5 content)
- Day 5: EKS/IRSA + CI/CD/VS Code condensed (combine Day 6 + Day 7, focus interview Q&A over full pipeline build)

If you have the full **7 days**, follow the files in order — you'll walk into an interview able to describe a complete, opinionated, production Terraform platform from state management to CI/CD, backed by things you've actually typed and deployed this week.

**Good luck — you've got the depth already; this week just gives you the vocabulary and the hands-on proof to match it.**
