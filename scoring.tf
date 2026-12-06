# scoring.tf - ScoringEngine, injects portal and Help Desk (White/Gold infrastructure).
# Lives in the white subnet (whitenet.tf), 10.0.20.10, out of scope for Blue.
# NOTE: provider + required_providers live in main.tf (aws ~> 3.76.0). Do not
# re-declare them here.

data "aws_ami" "scoring_ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd/ubuntu-jammy-22.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

resource "aws_security_group" "scoring" {
  name        = "sg_scoring"
  description = "ScoringEngine security group"
  vpc_id      = aws_vpc.range.id

  ingress {
    from_port        = 80
    to_port          = 80
    protocol         = "tcp"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
    description      = "HTTP UI"
  }

  ingress {
    from_port        = 443
    to_port          = 443
    protocol         = "tcp"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
    description      = "HTTPS UI"
  }

  ingress {
    from_port        = 8080
    to_port          = 8080
    protocol         = "tcp"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
    description      = "Help Desk"
  }

  ingress {
    from_port   = 22
    to_port     = 22
    protocol    = "tcp"
    cidr_blocks = ["10.0.0.0/24"]
    description = "SSH from the bastion subnet only (not from the blue or red subnets)"
  }

  egress {
    from_port        = 0
    to_port          = 0
    protocol         = "-1"
    cidr_blocks      = ["0.0.0.0/0"]
    ipv6_cidr_blocks = ["::/0"]
    description      = "Allow all egress"
  }
}

resource "aws_instance" "scoring" {
  ami                    = data.aws_ami.scoring_ubuntu.id
  instance_type          = "t3.medium"
  availability_zone      = var.aws_availability_zone
  subnet_id              = aws_subnet.white_subnet.id
  private_ip             = "10.0.20.10"
  vpc_security_group_ids = [aws_security_group.scoring.id]
  key_name               = aws_key_pair.range_ssh_public_key.key_name

  # range-gold: the SSM lifeline role plus the right to send recovery commands (iam.tf)
  iam_instance_profile = aws_iam_instance_profile.range_gold.name

  # Heredoc body and closing EOF are flush-left so the shebang lands at column 0.
  user_data = <<-EOF
#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y docker.io docker-compose-v2
systemctl enable docker
systemctl start docker
mkdir -p /opt/scoring
EOF

  tags = {
    Name = "Scoring"
  }
}

resource "aws_eip" "scoring" {
  instance = aws_instance.scoring.id
  vpc      = true
}
