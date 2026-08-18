# Terraform AWS Hands-On Labs

Self-study curriculum for building senior DevOps/Cloud interview-readiness with Terraform on AWS. Each day pairs a concept doc with a hands-on lab folder.

## Structure

| Day | Doc | Lab folder | Status |
|---|---|---|---|
| 1 | [Day1_Fundamentals_and_Remote_State.md](Day1_Fundamentals_and_Remote_State.md) | `day-1-lab/` | Complete |
| 2 | [Day2_Modules_Design_and_Versioning.md](Day2_Modules_Design_and_Versioning.md) | `day-2-lab/` | Complete |
| 3 | [Day3_State_File_Deep_Dive.md](Day3_State_File_Deep_Dive.md) | `day-3-lab/` | Complete |
| 4 | [Day4_Credential_Management_and_Security.md](Day4_Credential_Management_and_Security.md) | `day-4-lab/` | Complete |
| 5 | [Day5_Production_VPC_Hands_On.md](Day5_Production_VPC_Hands_On.md) | `day-5-lab/` | Complete (incl. bonus ALB/EC2 exercise) |
| 6 | [Day6_EKS_and_IRSA_Hands_On.md](Day6_EKS_and_IRSA_Hands_On.md) | — | **Not practiced** |
| 7 | [Day7_CICD_PolicyAsCode_VSCode_and_Final_Review.md](Day7_CICD_PolicyAsCode_VSCode_and_Final_Review.md) | — | **Not practiced** |
| Bonus | [Bonus_Secure_EC2_Access_and_Secret_Handling.md](Bonus_Secure_EC2_Access_and_Secret_Handling.md) | — | Reading only |

Q&A explanations and troubleshooting write-ups from each session are appended to [additional-notes.md](additional-notes.md).

## Lab folder conventions

- `environments/<env>/<component>/` — one root module per component per environment (e.g. `environments/dev/networking/`), each with its own `backend.tf` state key.
- `modules/<name>/` — reusable modules live at the lab's top level (see `day-5-lab/modules/vpc/`), consumed by environment root modules via relative `source` paths.
- Every root module carries its own `versions.tf` (Terraform + provider version constraints) and `backend.tf` (S3 backend config).

## Prerequisites

- Terraform >= 1.7.0
- AWS CLI configured with a profile that can assume/create IAM, VPC, EC2, S3, DynamoDB, CloudWatch, and Secrets Manager resources
- An S3 bucket (+ optionally DynamoDB table, superseded by native S3 locking on Terraform >= 1.10) for remote state, bootstrapped in `day-1-lab/bootstrapping/`
