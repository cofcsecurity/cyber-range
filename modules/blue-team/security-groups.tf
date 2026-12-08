# Least-privilege security groups for the six Linux blue boxes. The four Windows
# ENIs (10.0.10.50 / .15 / .25 / .60) stay on range_default_sg: AD and the
# domain members use many ports, and the blue subnet has no public addresses.
#
# Model: restricted INGRESS, open EGRESS.
#   - Ingress is limited to each box's service ports from the VPC CIDR
#     (10.0.0.0/16), so every internal actor keeps its legitimate path - blue
#     peers, the red Kali box (10.0.30.10), the bastion, the scoring box - while
#     the internet (0.0.0.0/0) cannot reach an internal service port directly
#     (range_default_sg allows everything).
#   - Egress stays open (0.0.0.0/0) so outbound paths (web -> its DBs,
#     box -> DNS) cannot regress from a mis-ordered ingress rule.
#   - SSH (22) is allowed from the VPC CIDR for admin / inter-box reach.
#   - The web box also allows 80/443 from 0.0.0.0/0. To make it internal-only,
#     delete the two "from 0.0.0.0/0" ingress blocks on sg_blue_web.
#
# This file only DEFINES the groups. The six ENIs that attach to them are wired
# in bluenet.tf: blue_dns_nic, blue_web_nic, blue_CODB_nic, blue_COS_nic,
# blue_mail_nic, blue_ubuntu_nic.

# ---- Blue DNS (10.0.10.5) - Debian DNS, data.aws_ami.dns ----
resource "aws_security_group" "sg_blue_dns" {
  name   = "sg_blue_dns${var.suffix}"
  vpc_id = var.vpc_id

  ingress {
    description = "DNS tcp from VPC"
    protocol    = "tcp"
    from_port   = 53
    to_port     = 53
    cidr_blocks = var.range_cidrs
  }
  ingress {
    description = "DNS udp from VPC"
    protocol    = "udp"
    from_port   = 53
    to_port     = 53
    cidr_blocks = var.range_cidrs
  }
  ingress {
    description = "SSH from VPC"
    protocol    = "tcp"
    from_port   = 22
    to_port     = 22
    cidr_blocks = var.range_cidrs
  }
  egress {
    description = "Allow all egress"
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "sg_blue_dns${var.suffix}" }
}

# ---- Blue Webserver (10.0.10.10) - Ubuntu Django, data.aws_ami.ubuntu-django ----
resource "aws_security_group" "sg_blue_web" {
  name   = "sg_blue_web${var.suffix}"
  vpc_id = var.vpc_id

  ingress {
    description = "HTTP from anywhere (internet-facing web target)"
    protocol    = "tcp"
    from_port   = 80
    to_port     = 80
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    description = "HTTPS from anywhere (internet-facing web target)"
    protocol    = "tcp"
    from_port   = 443
    to_port     = 443
    cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    description = "Django admin/dev port from VPC only"
    protocol    = "tcp"
    from_port   = 8000
    to_port     = 8000
    cidr_blocks = var.range_cidrs
  }
  ingress {
    description = "SSH from VPC"
    protocol    = "tcp"
    from_port   = 22
    to_port     = 22
    cidr_blocks = var.range_cidrs
  }
  egress {
    description = "Allow all egress"
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "sg_blue_web${var.suffix}" }
}

# ---- Blue CentOS DB (10.0.10.20) - CentOS MySQL, data.aws_ami.centos-db ----
resource "aws_security_group" "sg_blue_codb" {
  name   = "sg_blue_codb${var.suffix}"
  vpc_id = var.vpc_id

  ingress {
    description = "MySQL from VPC"
    protocol    = "tcp"
    from_port   = 3306
    to_port     = 3306
    cidr_blocks = var.range_cidrs
  }
  ingress {
    description = "SSH from VPC"
    protocol    = "tcp"
    from_port   = 22
    to_port     = 22
    cidr_blocks = var.range_cidrs
  }
  egress {
    description = "Allow all egress"
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "sg_blue_codb${var.suffix}" }
}

# ---- Blue CentOS Samba (10.0.10.30) - CentOS Samba fileshare, data.aws_ami.centos-samba ----
resource "aws_security_group" "sg_blue_samba" {
  name   = "sg_blue_samba${var.suffix}"
  vpc_id = var.vpc_id

  ingress {
    description = "SMB (netbios-ssn) from VPC"
    protocol    = "tcp"
    from_port   = 139
    to_port     = 139
    cidr_blocks = var.range_cidrs
  }
  ingress {
    description = "SMB from VPC"
    protocol    = "tcp"
    from_port   = 445
    to_port     = 445
    cidr_blocks = var.range_cidrs
  }
  ingress {
    description = "SSH from VPC"
    protocol    = "tcp"
    from_port   = 22
    to_port     = 22
    cidr_blocks = var.range_cidrs
  }
  egress {
    description = "Allow all egress"
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "sg_blue_samba${var.suffix}" }
}

# ---- Blue Ubuntu Mail (10.0.10.40) - Ubuntu mail, data.aws_ami.ubuntu-email ----
resource "aws_security_group" "sg_blue_mail" {
  name   = "sg_blue_mail${var.suffix}"
  vpc_id = var.vpc_id

  ingress {
    description = "SMTP from VPC"
    protocol    = "tcp"
    from_port   = 25
    to_port     = 25
    cidr_blocks = var.range_cidrs
  }
  ingress {
    description = "IMAP from VPC"
    protocol    = "tcp"
    from_port   = 143
    to_port     = 143
    cidr_blocks = var.range_cidrs
  }
  ingress {
    description = "SMTP submission from VPC"
    protocol    = "tcp"
    from_port   = 587
    to_port     = 587
    cidr_blocks = var.range_cidrs
  }
  ingress {
    description = "IMAPS from VPC"
    protocol    = "tcp"
    from_port   = 993
    to_port     = 993
    cidr_blocks = var.range_cidrs
  }
  ingress {
    description = "Webmail (Roundcube) from VPC"
    protocol    = "tcp"
    from_port   = 80
    to_port     = 80
    cidr_blocks = var.range_cidrs
  }
  ingress {
    description = "SSH from VPC"
    protocol    = "tcp"
    from_port   = 22
    to_port     = 22
    cidr_blocks = var.range_cidrs
  }
  egress {
    description = "Allow all egress"
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "sg_blue_mail${var.suffix}" }
}

# ---- Blue Ubuntu / Mongo (10.0.10.80) - MongoDB, data.aws_ami.mongo ----
resource "aws_security_group" "sg_blue_mongo" {
  name   = "sg_blue_mongo${var.suffix}"
  vpc_id = var.vpc_id

  ingress {
    description = "MongoDB from VPC"
    protocol    = "tcp"
    from_port   = 27017
    to_port     = 27017
    cidr_blocks = var.range_cidrs
  }
  ingress {
    description = "SSH from VPC"
    protocol    = "tcp"
    from_port   = 22
    to_port     = 22
    cidr_blocks = var.range_cidrs
  }
  egress {
    description = "Allow all egress"
    protocol    = "-1"
    from_port   = 0
    to_port     = 0
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "sg_blue_mongo${var.suffix}" }
}
