# Per-range S3 bucket for plants fallback when user data exceeds 15 KB.
# Deleted by scripts/range-down.sh; leak-checked.
resource "aws_s3_bucket" "range_plants" {
  bucket        = "range-plants-${local.range_id}"
  force_destroy = true

  # Only values known at plan time: a tag built from the VPC id (unknown until apply) makes
  # the 3.x provider fail with "inconsistent final plan" on tags_all, now and then. The
  # bucket name already carries the range id.
  tags = {
    Name = "range-plants-bucket"
  }
}

resource "aws_s3_bucket_public_access_block" "range_plants" {
  bucket                  = aws_s3_bucket.range_plants.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "range_plants" {
  bucket = aws_s3_bucket.range_plants.id
  versioning_configuration {
    status = "Disabled"
  }
}
