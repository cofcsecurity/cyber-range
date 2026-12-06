# Entry point: Terraform and provider versions, the VPC (10.0.0.0/16) every box
# lives in, the internet gateway, the allow-all default security group, the SSH key
# pair, and `range_id` (the VPC id without its prefix, used to name per-range things).
# Subnets live in bastion.tf, bluenet.tf, rednet.tf and whitenet.tf; the tighter
# security groups for the Linux boxes are in security-groups.tf.
# Terraform language basics: https://developer.hashicorp.com/terraform/language
terraform {
  required_version = ">= 1.5.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 3.76.0"
    }
  }
}

provider "aws" {
  region = var.aws_region
  # lets the gold role's SSM permission name this project's instances only (iam.tf)
  default_tags {
    tags = { Project = "cyber-range" }
  }
}

resource "aws_vpc" "range" {
  cidr_block = "10.0.0.0/16"

  tags = {
    Name = "range_vpc"
  }
}

resource "aws_security_group" "range_default_sg" {
  name        = "range_default_sg"
  description = "Range default security group"
  vpc_id      = aws_vpc.range.id
  ingress {
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
    description      = "Allow all"
    from_port        = 0
    to_port          = 0
    protocol         = "-1"
  }

  egress {
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
    description      = "Allow all"
    from_port        = 0
    to_port          = 0
    protocol         = "-1"
  }
}

resource "aws_internet_gateway" "range_gateway" {
  vpc_id = aws_vpc.range.id

  tags = {
    Name = "range_gateway"
  }
}

resource "aws_key_pair" "range_ssh_public_key" {
  key_name   = "range_key"
  public_key = var.range_ssh_public_key
}

locals {
  range_id = replace(aws_vpc.range.id, "vpc-", "")
}
