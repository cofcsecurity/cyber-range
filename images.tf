# Looks up the machine images (AMIs) each box starts from. The custom ones are owned
# by this AWS account ("self") and were imported or baked outside this repo, so the
# lookups here fail if the images are missing from the account. `most_recent`
# picks the newest image with a matching name.
# https://registry.terraform.io/providers/hashicorp/aws/3.76.0/docs/data-sources/ami
data "aws_ami" "kali" {
  most_recent = true
  owners      = ["self"]

  filter {
    name   = "name"
    values = ["red-kali"]
  }
}

data "aws_ami" "dns" {
  most_recent = true
  owners      = ["self"]

  filter {
    name   = "name"
    values = ["blue-debian-dnsmasq"]
  }
}

data "aws_ami" "mongo" {
  most_recent = true
  owners      = ["self"]

  filter {
    name   = "name"
    values = ["blue-ubuntu-mongodb"]
  }
}


data "aws_ami" "windows-ad" {
  most_recent = true
  owners      = ["self"]

  filter {
    name   = "name"
    values = ["import-ami-0f808d07ca3fa3e2c"]
  }
}

data "aws_ami" "windows-db" {
  most_recent = true
  owners      = ["self"]

  filter {
    name   = "name"
    values = ["import-ami-02c9d05d585fe5474"]
  }
}

data "aws_ami" "ubuntu-django" {
  most_recent = true
  owners      = ["self"]

  filter {
    name   = "name"
    values = ["blue-ubuntu-django"]
  }
}

data "aws_ami" "centos-samba" {
  most_recent = true
  owners      = ["self"]

  filter {
    name   = "name"
    values = ["blue-centOS-samba"]
  }
}

data "aws_ami" "centos-db" {
  most_recent = true
  owners      = ["self"]

  filter {
    name   = "name"
    values = ["blue-centOS-mysql"]
  }
}

data "aws_ami" "ubuntu-email" {
  most_recent = true
  owners      = ["self"]

  filter {
    name   = "name"
    values = ["blue-ubuntu-email"]
  }
}