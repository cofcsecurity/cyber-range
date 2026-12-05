# IAM resources for the SSM lifeline (Phase 6).
# Managed policy AmazonSSMManagedInstanceCore + inline s3:GetObject for the range bucket.

resource "aws_iam_role" "range_ssm" {
  name = "range-ssm"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "range_ssm_managed" {
  role       = aws_iam_role.range_ssm.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "range_ssm_s3_objects" {
  name = "range_ssm_s3_objects"
  role = aws_iam_role.range_ssm.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "s3:GetObject"
      Resource = "${aws_s3_bucket.range_plants.arn}/*"
    }]
  })
}

resource "aws_iam_instance_profile" "range_ssm" {
  name = "range-ssm-profile"
  role = aws_iam_role.range_ssm.name
}
