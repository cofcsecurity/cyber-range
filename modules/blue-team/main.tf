# Notes: PLEASE DO NOT CHANGE IP ADDRESSES AS THIS WILL BREAK SERVICES 
# Most services are preconfigured with the ip addresses already so if you change the webserver
# or database IP's it will break things.  


resource "aws_subnet" "blue_subnet" {
  vpc_id            = var.vpc_id
  cidr_block        = "${var.prefix}.0/24"
  availability_zone = var.availability_zone
}

resource "aws_route_table_association" "blue_routes" {
  subnet_id      = aws_subnet.blue_subnet.id
  route_table_id = var.route_table_id
}

resource "aws_network_acl" "blue_subnet_acl" {
  vpc_id     = var.vpc_id
  subnet_ids = [aws_subnet.blue_subnet.id]

  # Teams cannot reach each other, in a constant number of rules (not one deny per other team, which grows with the square of the
  # team count and passes the 20 rules per direction quota at about 20 teams). Rules are tried in order: the team's own /24 is allowed
  # first, then every Blue address block (teams 1-10 in 10.0.10.0/23, 10.0.12.0/22 and 10.0.16.0/22, teams 11 and up in 10.16.0.0/12)
  # is refused, then everything else (the jump box, red, scoring, the internet through the NAT) is allowed.
  ingress {
    action     = "allow"
    cidr_block = "${var.prefix}.0/24"
    from_port  = 0
    to_port    = 0
    protocol   = "-1"
    rule_no    = 10
  }
  egress {
    action     = "allow"
    cidr_block = "${var.prefix}.0/24"
    from_port  = 0
    to_port    = 0
    protocol   = "-1"
    rule_no    = 10
  }

  dynamic "ingress" {
    for_each = { for i, c in local.blue_blocks : tostring(20 + i) => c }
    content {
      action     = "deny"
      cidr_block = ingress.value
      from_port  = 0
      to_port    = 0
      protocol   = "-1"
      rule_no    = tonumber(ingress.key)
    }
  }

  dynamic "egress" {
    for_each = { for i, c in local.blue_blocks : tostring(20 + i) => c }
    content {
      action     = "deny"
      cidr_block = egress.value
      from_port  = 0
      to_port    = 0
      protocol   = "-1"
      rule_no    = tonumber(egress.key)
    }
  }

  ingress {
    action     = "allow"
    cidr_block = "0.0.0.0/0"
    from_port  = 0
    to_port    = 0
    protocol   = "-1"
    rule_no    = 100
  }

  egress {
    action     = "allow"
    cidr_block = "0.0.0.0/0"
    from_port  = 0
    to_port    = 0
    protocol   = "-1"
    rule_no    = 100
  }
}

locals {
  # every Blue address block, as few CIDRs as it takes: 10.0.10-19.x as three, and the blue supernet as one
  blue_blocks = ["10.0.10.0/23", "10.0.12.0/22", "10.0.16.0/22", "10.16.0.0/12"]
}


// start of images primary CORE images

// Debian DNS
resource "aws_network_interface" "blue_dns_nic" {
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["${var.prefix}.5"]
  security_groups = [aws_security_group.sg_blue_dns.id]

  tags = {
    Name = "range_blue_dns${var.suffix}"
  }
}

resource "aws_instance" "blue_dns" {
  ami               = var.amis["dns"]
  instance_type     = "t3.micro"
  availability_zone = var.availability_zone
  key_name          = var.key_name

  metadata_options {
    http_tokens   = "required" # IMDSv2 only: a web SSRF cannot read the box role
    http_endpoint = "enabled"
  }

  network_interface {
    network_interface_id = aws_network_interface.blue_dns_nic.id
    device_index         = 0
  }

  iam_instance_profile = var.ssm_profile

  tags = {
    "Name" = "Blue DNS${var.label}"
  }
}

// Ubuntu WebServer
resource "aws_network_interface" "blue_web_nic" {
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["${var.prefix}.10"]
  security_groups = [aws_security_group.sg_blue_web.id]

  tags = {
    Name = "range_blue_web${var.suffix}"
  }
}

resource "aws_instance" "blue_web" {
  ami               = var.amis["ubuntu-django"]
  instance_type     = "t3.micro"
  availability_zone = var.availability_zone
  key_name          = var.key_name

  metadata_options {
    http_tokens   = "required" # IMDSv2 only: a web SSRF cannot read the box role
    http_endpoint = "enabled"
  }

  network_interface {
    network_interface_id = aws_network_interface.blue_web_nic.id
    device_index         = 0
  }

  iam_instance_profile = var.ssm_profile

  tags = {
    "Name" = "Blue Webserver${var.label}"
  }
}

// CentOS Database
resource "aws_network_interface" "blue_CODB_nic" {
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["${var.prefix}.20"]
  security_groups = [aws_security_group.sg_blue_codb.id]

  tags = {
    Name = "range_blue_codb${var.suffix}"
  }
}

resource "aws_instance" "blue_CODB" {
  ami = var.amis["centos-db"]
  # 2 GB: with mysqld already running at boot, a 1 GB box ran out of memory before provisioning
  # could add swap, stopped answering SSH (instance status "impaired") and hung the build (2026-12-06)
  instance_type     = "t3.small"
  availability_zone = var.availability_zone
  key_name          = var.key_name

  metadata_options {
    http_tokens   = "required" # IMDSv2 only: a web SSRF cannot read the box role
    http_endpoint = "enabled"
  }

  network_interface {
    network_interface_id = aws_network_interface.blue_CODB_nic.id
    device_index         = 0
  }

  iam_instance_profile = var.ssm_profile

  # swap from first boot (cloud-init runs this once), so the box has it before anyone logs in;
  # provision/mysql.sh adds it too if it is missing
  user_data = <<-EOF
    #!/bin/bash
    if ! swapon --show | grep -q .; then
      fallocate -l 1G /swapfile && chmod 600 /swapfile && mkswap /swapfile && swapon /swapfile
      grep -q '^/swapfile' /etc/fstab || echo '/swapfile none swap sw 0 0' >> /etc/fstab
    fi
  EOF

  tags = {
    "Name" = "Blue CentOS DB${var.label}"
  }
}

// CentOS Samba Fileshare
resource "aws_network_interface" "blue_COS_nic" {
  count           = var.boxes.samba ? 1 : 0
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["${var.prefix}.30"]
  security_groups = [aws_security_group.sg_blue_samba.id]

  tags = {
    Name = "range_blue_cos${var.suffix}"
  }
}

resource "aws_instance" "blue_centos_samba" {
  count             = var.boxes.samba ? 1 : 0
  ami               = var.amis["centos-samba"]
  instance_type     = "t3.micro"
  availability_zone = var.availability_zone
  key_name          = var.key_name

  metadata_options {
    http_tokens   = "required" # IMDSv2 only: a web SSRF cannot read the box role
    http_endpoint = "enabled"
  }

  network_interface {
    network_interface_id = aws_network_interface.blue_COS_nic[0].id
    device_index         = 0
  }

  iam_instance_profile = var.ssm_profile

  tags = {
    "Name" = "Blue CentOS Samba${var.label}"
  }
}


// Windows Active Directory
resource "aws_network_interface" "blue_win_ad_nic" {
  count           = var.boxes.dc ? 1 : 0
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["${var.prefix}.60"]
  security_groups = [var.default_sg_id]

  tags = {
    Name = "range_blue_win_ad${var.suffix}"
  }

}

resource "aws_instance" "blue_windows_ad" {
  count             = var.boxes.dc ? 1 : 0
  ami               = var.amis["windows-ad"]
  instance_type     = "t3.medium"
  availability_zone = var.availability_zone
  key_name          = var.key_name

  # Imported AMI maps its root volume with DeleteOnTermination=false, which
  # leaves a billed orphan volume behind on every destroy.
  root_block_device {
    delete_on_termination = true
  }

  network_interface {
    network_interface_id = aws_network_interface.blue_win_ad_nic[0].id
    device_index         = 0
  }

  iam_instance_profile = var.ssm_profile

  # Domain controller (the AMI already is one): resets the admin password and adds the company users.
  user_data = "<powershell>\n${templatefile("${path.module}/../../provision/windows-box.ps1.tftpl", {
    hostname = "AD-Server", role = "dc", ad_domain = var.ad_domain, domain = "range.internal", samba_pw = var.smb_password, config = var.windows_cfg["dc"], scenario_script = var.scen_ps1["dc"], ssm_msi_url = var.ssm_msi_url, dns_ip = var.team == "1" ? "" : var.dns_ip
  })}\n</powershell>"

  tags = {
    "Name" = "Blue Windows AD${var.label}"
  }
}

resource "aws_network_interface" "blue_win_db_nic" {
  count           = var.boxes.fs ? 1 : 0
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["${var.prefix}.50"]
  security_groups = [var.default_sg_id]

  tags = {
    Name = "range_blue_windows-1${var.suffix}"
  }

}

resource "aws_instance" "blue_windows_db" {
  count             = var.boxes.fs ? 1 : 0
  ami               = var.amis["windows-db"]
  instance_type     = "t3.small"
  availability_zone = var.availability_zone
  key_name          = var.key_name

  # Imported AMI maps its root volume with DeleteOnTermination=false, which
  # leaves a billed orphan volume behind on every destroy.
  root_block_device {
    delete_on_termination = true
  }

  network_interface {
    network_interface_id = aws_network_interface.blue_win_db_nic[0].id
    device_index         = 0
  }

  iam_instance_profile = var.ssm_profile

  # File server: SMB shares (Public, Finance, HR, Engineering). Log on the box: C:\range-setup.log.
  user_data = "<powershell>\n${templatefile("${path.module}/../../provision/windows-box.ps1.tftpl", {
    hostname = "ACMEE-FS1", role = "fileserver", ad_domain = var.ad_domain, domain = "range.internal", samba_pw = var.smb_password, config = var.windows_cfg["fs"], scenario_script = var.scen_ps1["fs"], ssm_msi_url = var.ssm_msi_url, dns_ip = var.team == "1" ? "" : var.dns_ip
  })}\n</powershell>"

  tags = {
    "Name" = "Blue Windows DB${var.label}"
  }
}

// Ubuntu Mail Server
resource "aws_network_interface" "blue_mail_nic" {
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["${var.prefix}.40"]
  security_groups = [aws_security_group.sg_blue_mail.id]

  tags = {
    Name = "range_blue_mail${var.suffix}"
  }
}

resource "aws_instance" "blue_ubuntu_mail" {
  ami               = var.amis["ubuntu-email"]
  instance_type     = "t3.small"
  availability_zone = var.availability_zone
  key_name          = var.key_name

  metadata_options {
    http_tokens   = "required" # IMDSv2 only: a web SSRF cannot read the box role
    http_endpoint = "enabled"
  }

  network_interface {
    network_interface_id = aws_network_interface.blue_mail_nic.id
    device_index         = 0
  }

  iam_instance_profile = var.ssm_profile

  tags = {
    "Name" = "Blue Ubuntu Mail${var.label}"
  }
}

// empty DB server
resource "aws_network_interface" "blue_ubuntu_nic" {
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["${var.prefix}.80"]
  security_groups = [aws_security_group.sg_blue_mongo.id]

  tags = {
    Name = "range_blue_ubuntu${var.suffix}"
  }
}

resource "aws_instance" "blue_ubuntu" {
  ami               = var.amis["mongo"]
  instance_type     = "t3.micro"
  availability_zone = var.availability_zone
  key_name          = var.key_name

  metadata_options {
    http_tokens   = "required" # IMDSv2 only: a web SSRF cannot read the box role
    http_endpoint = "enabled"
  }

  network_interface {
    network_interface_id = aws_network_interface.blue_ubuntu_nic.id
    device_index         = 0
  }

  iam_instance_profile = var.ssm_profile

  tags = {
    "Name" = "Blue Ubuntu${var.label}"
  }
}


// shadow team memeber machines are listed below. More can be added as needed

resource "aws_network_interface" "ws1" {
  count           = var.boxes.ws1 ? 1 : 0
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["${var.prefix}.15"]
  security_groups = [var.default_sg_id]

  tags = {
    Name = "range_blue_windows-1${var.suffix}"
  }

}

resource "aws_instance" "windows-server-1" {
  count             = var.boxes.ws1 ? 1 : 0
  ami               = var.amis["windows-db"]
  instance_type     = "t3.small"
  availability_zone = var.availability_zone
  key_name          = var.key_name

  # Imported AMI maps its root volume with DeleteOnTermination=false, which
  # leaves a billed orphan volume behind on every destroy.
  root_block_device {
    delete_on_termination = true
  }

  network_interface {
    network_interface_id = aws_network_interface.ws1[0].id
    device_index         = 0
  }

  iam_instance_profile = var.ssm_profile

  # Employee workstation: local accounts, RDP, share mapping, domain join and a task
  # that simulates daily use. Setup log on the box: C:\range-setup.log.
  user_data = "<powershell>\n${templatefile("${path.module}/../../provision/windows-box.ps1.tftpl", {
    hostname = "ACMEE-WS1", role = "workstation", ad_domain = var.ad_domain, domain = "range.internal", samba_pw = var.smb_password, config = var.windows_cfg["ws1"], scenario_script = var.scen_ps1["ws1"], ssm_msi_url = var.ssm_msi_url, dns_ip = var.team == "1" ? "" : var.dns_ip
  })}\n</powershell>"

  tags = {
    "Name" = "Blue Windows 1${var.label}"
  }

}


resource "aws_network_interface" "ws2" {
  count           = var.boxes.ws2 ? 1 : 0
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["${var.prefix}.25"]
  security_groups = [var.default_sg_id]

  tags = {
    Name = "range_blue_windows-1${var.suffix}"
  }

}

resource "aws_instance" "windows-server-2" {
  count             = var.boxes.ws2 ? 1 : 0
  ami               = var.amis["windows-db"]
  instance_type     = "t3.small"
  availability_zone = var.availability_zone
  key_name          = var.key_name

  # Imported AMI maps its root volume with DeleteOnTermination=false, which
  # leaves a billed orphan volume behind on every destroy.
  root_block_device {
    delete_on_termination = true
  }

  network_interface {
    network_interface_id = aws_network_interface.ws2[0].id
    device_index         = 0
  }

  iam_instance_profile = var.ssm_profile

  # Employee workstation: local accounts, RDP, share mapping, domain join and a task
  # that simulates daily use. Setup log on the box: C:\range-setup.log.
  user_data = "<powershell>\n${templatefile("${path.module}/../../provision/windows-box.ps1.tftpl", {
    hostname = "ACMEE-WS2", role = "workstation", ad_domain = var.ad_domain, domain = "range.internal", samba_pw = var.smb_password, config = var.windows_cfg["ws2"], scenario_script = var.scen_ps1["ws2"], ssm_msi_url = var.ssm_msi_url, dns_ip = var.team == "1" ? "" : var.dns_ip
  })}\n</powershell>"

  tags = {
    "Name" = "Blue Windows 2${var.label}"
  }

}


