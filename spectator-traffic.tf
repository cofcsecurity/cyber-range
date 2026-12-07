# The spectator overview's traffic view (docs/spectator.md "Traffic", scoring/overview/traffic.py).
# Off unless ENABLE_SPECTATOR_TRAFFIC=1 (var.spectator_traffic) and the scoring box is built.
#
# VPC Flow Logs are recorded by AWS outside the instances: no agent, no capture, no extra packets, nothing
# for Red or Blue to see or stop. Records carry addresses, ports, counts and accept/reject, never contents.
# They go to a CloudWatch log group kept for one day; the scoring box's collector may only read that group.
# https://docs.aws.amazon.com/vpc/latest/userguide/flow-logs-cwl.html

locals {
  spectator_traffic = var.spectator_traffic && var.enable_scoring
  # must match FIELDS in scoring/overview/traffic.py
  flow_log_format = "$${flow-direction} $${srcaddr} $${dstaddr} $${srcport} $${dstport} $${protocol} $${packets} $${bytes} $${start} $${end} $${action} $${tcp-flags}"
}

resource "aws_cloudwatch_log_group" "spectator_traffic" {
  count             = local.spectator_traffic ? 1 : 0
  name              = "/cyber-range/spectator-traffic"
  retention_in_days = 1
}

resource "aws_iam_role" "spectator_flow_logs" {
  count = local.spectator_traffic ? 1 : 0
  name  = "range-spectator-flow-logs"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "vpc-flow-logs.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

resource "aws_iam_role_policy" "spectator_flow_logs" {
  count = local.spectator_traffic ? 1 : 0
  name  = "write_spectator_traffic"
  role  = aws_iam_role.spectator_flow_logs[0].id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"]
      Resource = "${aws_cloudwatch_log_group.spectator_traffic[0].arn}:*"
    }]
  })
}

resource "aws_flow_log" "spectator_traffic" {
  count                    = local.spectator_traffic ? 1 : 0
  vpc_id                   = aws_vpc.range.id
  traffic_type             = "ALL"
  max_aggregation_interval = 60
  log_destination_type     = "cloud-watch-logs"
  log_destination          = aws_cloudwatch_log_group.spectator_traffic[0].arn
  iam_role_arn             = aws_iam_role.spectator_flow_logs[0].arn
  log_format               = local.flow_log_format
}

# the scoring box (range-gold role, iam.tf) may read this one group and nothing else in CloudWatch Logs
resource "aws_iam_role_policy" "range_gold_read_traffic" {
  count = local.spectator_traffic ? 1 : 0
  name  = "range_gold_read_spectator_traffic"
  role  = aws_iam_role.range_gold.id

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect   = "Allow"
      Action   = "logs:FilterLogEvents"
      Resource = "${aws_cloudwatch_log_group.spectator_traffic[0].arn}:*"
    }]
  })
}
