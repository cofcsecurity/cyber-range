# Notes: PLEASE DO NOT CHANGE IP ADDRESSES AS THIS WILL BREAK SERVICES 
# Most services are preconfigured with the ip addresses already so if you change the webserver
# or database IP's it will break things.  


resource "aws_subnet" "blue_subnet" {
  vpc_id            = aws_vpc.range.id
  cidr_block        = "10.0.10.0/24"
  availability_zone = var.aws_availability_zone
}

resource "aws_route_table" "blue_routes" {
  vpc_id = aws_vpc.range.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.bastion_nat_gateway.id
  }
}

resource "aws_route_table_association" "blue_routes" {
  subnet_id      = aws_subnet.blue_subnet.id
  route_table_id = aws_route_table.blue_routes.id
}

resource "aws_network_acl" "blue_subnet_acl" {
  vpc_id     = aws_vpc.range.id
  subnet_ids = [aws_subnet.blue_subnet.id]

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


// start of images primary CORE images

// Debian DNS
resource "aws_network_interface" "blue_dns_nic" {
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["10.0.10.5"]
  security_groups = [aws_security_group.sg_blue_dns.id]

  tags = {
    Name = "range_blue_dns"
  }
}

resource "aws_instance" "blue_dns" {
  ami               = data.aws_ami.dns.id
  instance_type     = "t3.micro"
  availability_zone = var.aws_availability_zone
  key_name          = aws_key_pair.range_ssh_public_key.key_name

  metadata_options {
    http_tokens   = "required" # IMDSv2 only: a web SSRF cannot read the box role
    http_endpoint = "enabled"
  }

  network_interface {
    network_interface_id = aws_network_interface.blue_dns_nic.id
    device_index         = 0
  }

  iam_instance_profile = aws_iam_instance_profile.range_ssm.name

  tags = {
    "Name" = "Blue DNS"
  }
}

// Ubuntu WebServer
resource "aws_network_interface" "blue_web_nic" {
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["10.0.10.10"]
  security_groups = [aws_security_group.sg_blue_web.id]

  tags = {
    Name = "range_blue_web"
  }
}

resource "aws_instance" "blue_web" {
  ami               = data.aws_ami.ubuntu-django.id
  instance_type     = "t3.micro"
  availability_zone = var.aws_availability_zone
  key_name          = aws_key_pair.range_ssh_public_key.key_name

  metadata_options {
    http_tokens   = "required" # IMDSv2 only: a web SSRF cannot read the box role
    http_endpoint = "enabled"
  }

  network_interface {
    network_interface_id = aws_network_interface.blue_web_nic.id
    device_index         = 0
  }

  iam_instance_profile = aws_iam_instance_profile.range_ssm.name

  tags = {
    "Name" = "Blue Webserver"
  }
}

// CentOS Database
resource "aws_network_interface" "blue_CODB_nic" {
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["10.0.10.20"]
  security_groups = [aws_security_group.sg_blue_codb.id]

  tags = {
    Name = "range_blue_codb"
  }
}

resource "aws_instance" "blue_CODB" {
  ami = data.aws_ami.centos-db.id
  # 2 GB: with mysqld already running at boot, a 1 GB box ran out of memory before provisioning
  # could add swap, stopped answering SSH (instance status "impaired") and hung the build (2026-12-06)
  instance_type     = "t3.small"
  availability_zone = var.aws_availability_zone
  key_name          = aws_key_pair.range_ssh_public_key.key_name

  metadata_options {
    http_tokens   = "required" # IMDSv2 only: a web SSRF cannot read the box role
    http_endpoint = "enabled"
  }

  network_interface {
    network_interface_id = aws_network_interface.blue_CODB_nic.id
    device_index         = 0
  }

  iam_instance_profile = aws_iam_instance_profile.range_ssm.name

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
    "Name" = "Blue CentOS DB"
  }
}

// CentOS Samba Fileshare
resource "aws_network_interface" "blue_COS_nic" {
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["10.0.10.30"]
  security_groups = [aws_security_group.sg_blue_samba.id]

  tags = {
    Name = "range_blue_cos"
  }
}

resource "aws_instance" "blue_centos_samba" {
  ami               = data.aws_ami.centos-samba.id
  instance_type     = "t3.micro"
  availability_zone = var.aws_availability_zone
  key_name          = aws_key_pair.range_ssh_public_key.key_name

  metadata_options {
    http_tokens   = "required" # IMDSv2 only: a web SSRF cannot read the box role
    http_endpoint = "enabled"
  }

  network_interface {
    network_interface_id = aws_network_interface.blue_COS_nic.id
    device_index         = 0
  }

  iam_instance_profile = aws_iam_instance_profile.range_ssm.name

  tags = {
    "Name" = "Blue CentOS Samba"
  }
}


// Windows Active Directory
resource "aws_network_interface" "blue_win_ad_nic" {
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["10.0.10.60"]
  security_groups = [aws_security_group.range_default_sg.id]

  tags = {
    Name = "range_blue_win_ad"
  }

}

resource "aws_instance" "blue_windows_ad" {
  count             = var.enable_windows ? 1 : 0
  ami               = data.aws_ami.windows-ad.id
  instance_type     = "t3.medium"
  availability_zone = var.aws_availability_zone
  key_name          = aws_key_pair.range_ssh_public_key.key_name

  # Imported AMI maps its root volume with DeleteOnTermination=false, which
  # leaves a billed orphan volume behind on every destroy.
  root_block_device {
    delete_on_termination = true
  }

  network_interface {
    network_interface_id = aws_network_interface.blue_win_ad_nic.id
    device_index         = 0
  }

  iam_instance_profile = aws_iam_instance_profile.range_ssm.name

  # Domain controller (the AMI already is one): resets the admin password and adds the company users.
  user_data = "<powershell>\n${templatefile("${path.module}/provision/windows-box.ps1.tftpl", {
    hostname = "AD-Server", role = "dc", ad_domain = var.ad_domain, domain = "range.internal", samba_pw = local.smb_password, config = local.windows_cfg["dc"], scenario_script = local.scen_ps1["dc"], ssm_msi_url = var.ssm_msi_url
  })}\n</powershell>"

  tags = {
    "Name" = "Blue Windows AD"
  }
}

resource "aws_network_interface" "blue_win_db_nic" {
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["10.0.10.50"]
  security_groups = [aws_security_group.range_default_sg.id]

  tags = {
    Name = "range_blue_windows-1"
  }

}

resource "aws_instance" "blue_windows_db" {
  count             = var.enable_windows ? 1 : 0
  ami               = data.aws_ami.windows-db.id
  instance_type     = "t3.small"
  availability_zone = var.aws_availability_zone
  key_name          = aws_key_pair.range_ssh_public_key.key_name

  # Imported AMI maps its root volume with DeleteOnTermination=false, which
  # leaves a billed orphan volume behind on every destroy.
  root_block_device {
    delete_on_termination = true
  }

  network_interface {
    network_interface_id = aws_network_interface.blue_win_db_nic.id
    device_index         = 0
  }

  iam_instance_profile = aws_iam_instance_profile.range_ssm.name

  # File server: SMB shares (Public, Finance, HR, Engineering). Log on the box: C:\range-setup.log.
  user_data = "<powershell>\n${templatefile("${path.module}/provision/windows-box.ps1.tftpl", {
    hostname = "ACMEE-FS1", role = "fileserver", ad_domain = var.ad_domain, domain = "range.internal", samba_pw = local.smb_password, config = local.windows_cfg["fs"], scenario_script = local.scen_ps1["fs"], ssm_msi_url = var.ssm_msi_url
  })}\n</powershell>"

  tags = {
    "Name" = "Blue Windows DB"
  }
}

// Ubuntu Mail Server
resource "aws_network_interface" "blue_mail_nic" {
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["10.0.10.40"]
  security_groups = [aws_security_group.sg_blue_mail.id]

  tags = {
    Name = "range_blue_mail"
  }
}

resource "aws_instance" "blue_ubuntu_mail" {
  ami               = data.aws_ami.ubuntu-email.id
  instance_type     = "t3.small"
  availability_zone = var.aws_availability_zone
  key_name          = aws_key_pair.range_ssh_public_key.key_name

  metadata_options {
    http_tokens   = "required" # IMDSv2 only: a web SSRF cannot read the box role
    http_endpoint = "enabled"
  }

  network_interface {
    network_interface_id = aws_network_interface.blue_mail_nic.id
    device_index         = 0
  }

  iam_instance_profile = aws_iam_instance_profile.range_ssm.name

  tags = {
    "Name" = "Blue Ubuntu Mail"
  }
}

// empty DB server
resource "aws_network_interface" "blue_ubuntu_nic" {
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["10.0.10.80"]
  security_groups = [aws_security_group.sg_blue_mongo.id]

  tags = {
    Name = "range_blue_ubuntu"
  }
}

resource "aws_instance" "blue_ubuntu" {
  ami               = data.aws_ami.mongo.id
  instance_type     = "t3.micro"
  availability_zone = var.aws_availability_zone
  key_name          = aws_key_pair.range_ssh_public_key.key_name

  metadata_options {
    http_tokens   = "required" # IMDSv2 only: a web SSRF cannot read the box role
    http_endpoint = "enabled"
  }

  network_interface {
    network_interface_id = aws_network_interface.blue_ubuntu_nic.id
    device_index         = 0
  }

  iam_instance_profile = aws_iam_instance_profile.range_ssm.name

  tags = {
    "Name" = "Blue Ubuntu"
  }
}


// shadow team memeber machines are listed below. More can be added as needed

resource "aws_network_interface" "ws1" {
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["10.0.10.15"]
  security_groups = [aws_security_group.range_default_sg.id]

  tags = {
    Name = "range_blue_windows-1"
  }

}

resource "aws_instance" "windows-server-1" {
  count             = var.enable_windows ? 1 : 0
  ami               = data.aws_ami.windows-db.id
  instance_type     = "t3.small"
  availability_zone = var.aws_availability_zone
  key_name          = aws_key_pair.range_ssh_public_key.key_name

  # Imported AMI maps its root volume with DeleteOnTermination=false, which
  # leaves a billed orphan volume behind on every destroy.
  root_block_device {
    delete_on_termination = true
  }

  network_interface {
    network_interface_id = aws_network_interface.ws1.id
    device_index         = 0
  }

  iam_instance_profile = aws_iam_instance_profile.range_ssm.name

  # Employee workstation: local accounts, RDP, share mapping, domain join and a task
  # that simulates daily use. Setup log on the box: C:\range-setup.log.
  user_data = "<powershell>\n${templatefile("${path.module}/provision/windows-box.ps1.tftpl", {
    hostname = "ACMEE-WS1", role = "workstation", ad_domain = var.ad_domain, domain = "range.internal", samba_pw = local.smb_password, config = local.windows_cfg["ws1"], scenario_script = local.scen_ps1["ws1"], ssm_msi_url = var.ssm_msi_url
  })}\n</powershell>"

  tags = {
    "Name" = "Blue Windows 1"
  }

}


resource "aws_network_interface" "ws2" {
  subnet_id       = aws_subnet.blue_subnet.id
  private_ips     = ["10.0.10.25"]
  security_groups = [aws_security_group.range_default_sg.id]

  tags = {
    Name = "range_blue_windows-1"
  }

}

resource "aws_instance" "windows-server-2" {
  count             = var.enable_windows ? 1 : 0
  ami               = data.aws_ami.windows-db.id
  instance_type     = "t3.small"
  availability_zone = var.aws_availability_zone
  key_name          = aws_key_pair.range_ssh_public_key.key_name

  # Imported AMI maps its root volume with DeleteOnTermination=false, which
  # leaves a billed orphan volume behind on every destroy.
  root_block_device {
    delete_on_termination = true
  }

  network_interface {
    network_interface_id = aws_network_interface.ws2.id
    device_index         = 0
  }

  iam_instance_profile = aws_iam_instance_profile.range_ssm.name

  # Employee workstation: local accounts, RDP, share mapping, domain join and a task
  # that simulates daily use. Setup log on the box: C:\range-setup.log.
  user_data = "<powershell>\n${templatefile("${path.module}/provision/windows-box.ps1.tftpl", {
    hostname = "ACMEE-WS2", role = "workstation", ad_domain = var.ad_domain, domain = "range.internal", samba_pw = local.smb_password, config = local.windows_cfg["ws2"], scenario_script = local.scen_ps1["ws2"], ssm_msi_url = var.ssm_msi_url
  })}\n</powershell>"

  tags = {
    "Name" = "Blue Windows 2"
  }

}


