/* resource "aws_s3_bucket" "this" {
  bucket = "tf-import-test-bucket-ssn"
} */

import {
  to = aws_s3_bucket.this
  id = "tf-import-test-bucket-ssn"
}

#--- Output of `terraform state show aws_s3_bucket.this` after applying this resource file ---
# aws_s3_bucket.this:
/* resource "aws_s3_bucket" "this" {
    acceleration_status         = null
    arn                         = "arn:aws:s3:::tf-import-test-bucket-ssn"
    bucket                      = "tf-import-test-bucket-ssn"
    bucket_domain_name          = "tf-import-test-bucket-ssn.s3.amazonaws.com"
    bucket_prefix               = null
    bucket_regional_domain_name = "tf-import-test-bucket-ssn.s3.ap-south-1.amazonaws.com"
    force_destroy               = false
    hosted_zone_id              = "Z11RGJOFQNVJUP"
    id                          = "tf-import-test-bucket-ssn"
    object_lock_enabled         = false
    policy                      = null
    region                      = "ap-south-1"
    request_payer               = "BucketOwner"
    tags                        = {}
    tags_all                    = {}

    grant {
        id          = "8ed009d190d95e2664dca7cfa2e9d78fd474dddc2aa6ff50bad84acfe1b0b6b9"
        permissions = [
            "FULL_CONTROL",
        ]
        type        = "CanonicalUser"
        uri         = null
    }

    server_side_encryption_configuration {
        rule {
            bucket_key_enabled = false

            apply_server_side_encryption_by_default {
                kms_master_key_id = null
                sse_algorithm     = "AES256"
            }
        }
    }

    versioning {
        enabled    = false
        mfa_delete = false
    }
} */