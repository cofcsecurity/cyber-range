# The red subnet, 10.0.30.0/24: the Kali attacker box (10.0.30.10). Caldera, the red
# automation server, is in caldera.tf on the same subnet (10.0.30.20). Outbound
# traffic goes out through the bastion's NAT gateway.
resource "aws_subnet" "red_subnet" {
  vpc_id            = aws_vpc.range.id
  cidr_block        = "10.0.30.0/24"
  availability_zone = var.aws_availability_zone
}

resource "aws_route_table" "red_routes" {
  vpc_id = aws_vpc.range.id

  route {
    cidr_block     = "0.0.0.0/0"
    nat_gateway_id = aws_nat_gateway.bastion_nat_gateway.id
  }
}

resource "aws_route_table_association" "red_routes" {
  subnet_id      = aws_subnet.red_subnet.id
  route_table_id = aws_route_table.red_routes.id
}

resource "aws_network_acl" "red_subnet_acl" {
  vpc_id     = aws_vpc.range.id
  subnet_ids = [aws_subnet.red_subnet.id]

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

# N Kali boxes for Red (KALI_COUNT, default 1; docs/red-kali.md). Box 1 is the old "kalione" at 10.0.30.10 (the moved blocks keep an
# existing range's state); box n is 10.0.30.(9+n). The cap on the count is an INTENTIONAL safety net in kali-max.env.
locals {
  kali_cap_file = file("${path.module}/kali-max.env")
  max_kali      = tonumber(regex("(?m)^MAX_KALI=([0-9]+)", local.kali_cap_file)[0])
  kali_ceil     = tonumber(regex("(?m)^KALI_ADDRESS_CEILING=([0-9]+)", local.kali_cap_file)[0])
  kali_n        = var.enable_kali ? var.kali_count : 0
}

resource "terraform_data" "kali_valid" {
  input = local.kali_n
  lifecycle {
    precondition {
      condition     = local.max_kali >= 1 && local.max_kali <= local.kali_ceil
      error_message = "kali-max.env: MAX_KALI (${local.max_kali}) must be between 1 and ${local.kali_ceil}: Kali boxes use 10.0.30.10-19 and Caldera is 10.0.30.20."
    }
    precondition {
      condition     = local.kali_n >= 0 && local.kali_n <= local.max_kali
      error_message = "kali_count: ${local.kali_n} Kali boxes asked for, but this range allows 0 to ${local.max_kali}. The limit is an intentional safety net (kali-max.env; docs/red-kali.md says how to raise it)."
    }
  }
}

resource "aws_network_interface" "kalione_nic" {
  count           = local.kali_n
  subnet_id       = aws_subnet.red_subnet.id
  private_ips     = ["10.0.30.${10 + count.index}"]
  security_groups = [aws_security_group.range_default_sg.id]

  tags = {
    Name = count.index == 0 ? "range_kalione" : "range_kali${count.index + 1}"
  }
}

resource "aws_instance" "kalione" {
  count             = local.kali_n
  ami               = data.aws_ami.kali.id
  instance_type     = var.kali_instance_type
  availability_zone = var.aws_availability_zone
  key_name          = aws_key_pair.range_ssh_public_key.key_name

  metadata_options {
    http_tokens   = "required" # IMDSv2 only: a web SSRF cannot read the box role
    http_endpoint = "enabled"
  }

  network_interface {
    network_interface_id = aws_network_interface.kalione_nic[count.index].id
    device_index         = 0
  }

  iam_instance_profile = aws_iam_instance_profile.range_ssm.name

  tags = {
    "Name" = count.index == 0 ? "Kali One" : "Kali ${count.index + 1}"
  }

  depends_on = [terraform_data.kali_valid]
}
