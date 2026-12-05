# Per-range S3 bucket for plants fallback when user data exceeds 15 KB.
# Deleted by scripts/range-down.sh; leak-checked.
resource "aws_s3_bucket" "range_plants" {
  bucket        = "range-plants-${local.range_id}"
  force_destroy = true

  tags = {
    Name  = "range-plants-bucket"
    Range = local.range_id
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
