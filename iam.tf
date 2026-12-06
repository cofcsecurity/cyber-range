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

# The scoring box (Gold's help desk) also needs to *send* SSM commands, which the
# boxes' own role must never have: recover.py uses it to revive a box when SSH is
# broken, and for every Windows recovery. Only the two stock "run a script"
# documents, plus the read calls needed to find the instance and read the result.
# Run Command permissions: https://docs.aws.amazon.com/systems-manager/latest/userguide/security-iam.html
resource "aws_iam_role" "range_gold" {
  name = "range-gold"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy_attachment" "range_gold_managed" {
  role       = aws_iam_role.range_gold.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

resource "aws_iam_role_policy" "range_gold_run_command" {
  name = "range_gold_run_command"
  role = aws_iam_role.range_gold.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect = "Allow"
        Action = "ssm:SendCommand"
        Resource = [
          "arn:aws:ssm:${var.aws_region}::document/AWS-RunShellScript",
          "arn:aws:ssm:${var.aws_region}::document/AWS-RunPowerShellScript",
        ]
      },
      {
        # only this project's instances (tag set by the provider's default_tags), not whatever
        # else the account runs
        Effect    = "Allow"
        Action    = "ssm:SendCommand"
        Resource  = "arn:aws:ec2:${var.aws_region}:*:instance/*"
        Condition = { StringEquals = { "ssm:resourceTag/Project" = "cyber-range" } }
      },
      {
        Effect   = "Allow"
        Action   = ["ssm:GetCommandInvocation", "ssm:ListCommandInvocations", "ssm:DescribeInstanceInformation", "ec2:DescribeInstances"]
        Resource = "*"
      },
    ]
  })
}

resource "aws_iam_instance_profile" "range_gold" {
  name = "range-gold-profile"
  role = aws_iam_role.range_gold.name
}
