# The public edge of the range: subnet 10.0.0.0/24 with the bastion (jump box) players
# SSH and VPN into, its elastic IP, and the NAT gateway the private subnets (blue,
# red, white) use to reach the internet. Wide-open network ACL on purpose: the
# security groups and each box's own firewall do the restricting.
# NAT gateways: https://docs.aws.amazon.com/vpc/latest/userguide/vpc-nat-gateway.html
resource "aws_subnet" "bastion_subnet" {
  vpc_id            = aws_vpc.range.id
  cidr_block        = "10.0.0.0/24"
  availability_zone = var.aws_availability_zone
}

resource "aws_eip" "bastion_nat_gateway" {
  vpc = true
}

resource "aws_nat_gateway" "bastion_nat_gateway" {
  connectivity_type = "public"
  allocation_id     = aws_eip.bastion_nat_gateway.id
  subnet_id         = aws_subnet.bastion_subnet.id
}

resource "aws_route_table" "bastion_routes" {
  vpc_id = aws_vpc.range.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.range_gateway.id
  }
}

resource "aws_route_table_association" "bastion_routes" {
  subnet_id      = aws_subnet.bastion_subnet.id
  route_table_id = aws_route_table.bastion_routes.id
}

resource "aws_network_acl" "bastion_subnet_acl" {
  vpc_id     = aws_vpc.range.id
  subnet_ids = [aws_subnet.bastion_subnet.id]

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

resource "aws_instance" "bastion" {
  ami               = "ami-04505e74c0741db8d"
  instance_type     = "t2.medium"
  availability_zone = var.aws_availability_zone
  # group IDs in a VPC go in vpc_security_group_ids; security_groups (names)
  # made every later plan replace the bastion
  vpc_security_group_ids = [aws_security_group.range_default_sg.id]
  subnet_id              = aws_subnet.bastion_subnet.id
  key_name               = aws_key_pair.range_ssh_public_key.key_name

  metadata_options {
    http_tokens   = "required" # IMDSv2 only: a web SSRF cannot read the box role
    http_endpoint = "enabled"
  }

  iam_instance_profile = aws_iam_instance_profile.range_ssm.name

  tags = {
    "Name" = "Bastion"
  }
}

resource "aws_eip" "bastion" {
  instance = aws_instance.bastion.id
  vpc      = true
}
