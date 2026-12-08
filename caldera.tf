# caldera.tf - MITRE Caldera adversary-emulation server for automated red-team
# attacks. Lives in the red subnet next to Kali (10.0.30.20). Sandcat agents on
# the blue Linux boxes beacon to it (provision/caldera-agent.sh); a systemd
# timer on this box launches operations on a schedule (provision/caldera.sh).
#
# The server runs in Docker, built from the upstream release tag by
# provision/caldera.sh (egress goes through the bastion NAT gateway).

resource "aws_security_group" "sg_caldera" {
  name        = "sg_caldera"
  description = "Caldera C2: UI/API and agent contact from the VPC only"
  vpc_id      = aws_vpc.range.id

  ingress {
    description = "Caldera UI / API / HTTP agent contact from VPC (VPN, bastion, blue agents)"
    protocol    = "tcp"
    from_port   = 8888
    to_port     = 8888
    cidr_blocks = local.range_cidrs
  }
  ingress {
    description = "Read-only trigger clock (scripts/event-start.sh): timed plants on the blue boxes read it"
    protocol    = "tcp"
    from_port   = 8899
    to_port     = 8899
    cidr_blocks = local.range_cidrs
  }
  ingress {
    description = "SSH from VPC"
    protocol    = "tcp"
    from_port   = 22
    to_port     = 22
    cidr_blocks = local.range_cidrs
  }
  egress {
    description = "Allow all egress"
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "sg_caldera" }
}

resource "aws_network_interface" "caldera_nic" {
  subnet_id       = aws_subnet.red_subnet.id
  private_ips     = ["10.0.30.20"]
  security_groups = [aws_security_group.sg_caldera.id]

  tags = { Name = "range_caldera" }
}

resource "aws_instance" "caldera" {
  count             = var.enable_caldera_box ? 1 : 0
  ami               = data.aws_ami.scoring_ubuntu.id # stock Ubuntu 22.04 (Canonical)
  instance_type     = "t3.medium"                    # the UI build + plugins want ~4 GB
  availability_zone = var.aws_availability_zone
  key_name          = aws_key_pair.range_ssh_public_key.key_name

  metadata_options {
    http_tokens   = "required" # IMDSv2 only: a web SSRF cannot read the box role
    http_endpoint = "enabled"
  }

  network_interface {
    network_interface_id = aws_network_interface.caldera_nic.id
    device_index         = 0
  }

  iam_instance_profile = aws_iam_instance_profile.range_ssm.name

  root_block_device {
    volume_size           = 30
    delete_on_termination = true
  }

  user_data = <<-EOF
#!/bin/bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y docker.io git python3
systemctl enable --now docker
EOF

  tags = { Name = "Caldera" }
}
