# whitenet.tf - White/Gold team infrastructure: the scoring engine, the injects
# portal and the Help Desk. It is out of scope for the Blue team: its own subnet
# (10.0.20.0/24), separate from bluenet, and SSH only from the bastion subnet.
# Blue and red reach it only on the web ports (scoreboard, injects, help desk).
resource "aws_subnet" "white_subnet" {
  vpc_id            = aws_vpc.range.id
  cidr_block        = "10.0.20.0/24"
  availability_zone = var.aws_availability_zone

  tags = { Name = "range_white_subnet" }
}

resource "aws_route_table" "white_routes" {
  vpc_id = aws_vpc.range.id

  route {
    cidr_block = "0.0.0.0/0"
    gateway_id = aws_internet_gateway.range_gateway.id
  }

  tags = { Name = "range_white_routes" }
}

resource "aws_route_table_association" "white_routes" {
  subnet_id      = aws_subnet.white_subnet.id
  route_table_id = aws_route_table.white_routes.id
}

resource "aws_network_acl" "white_subnet_acl" {
  vpc_id     = aws_vpc.range.id
  subnet_ids = [aws_subnet.white_subnet.id]

  # The spectator overview is for spectators: nothing inside the range (blue, red, the jump box, VPN users)
  # may open it, and neither may anything coming out through the NAT gateway. Everything else on this
  # subnet is untouched.
  ingress {
    action     = "deny"
    cidr_block = "10.0.0.0/16"
    from_port  = 8090
    to_port    = 8090
    protocol   = "tcp"
    rule_no    = 90
  }

  # the blue supernet (teams 11 and up, docs/scale-plan.md) is "inside the range" too
  dynamic "ingress" {
    for_each = length(local.team_specs) > 10 ? ["10.16.0.0/12"] : []
    content {
      action     = "deny"
      cidr_block = ingress.value
      from_port  = 8090
      to_port    = 8090
      protocol   = "tcp"
      rule_no    = 92
    }
  }

  ingress {
    action     = "deny"
    cidr_block = "${aws_eip.bastion_nat_gateway.public_ip}/32"
    from_port  = 8090
    to_port    = 8090
    protocol   = "tcp"
    rule_no    = 91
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
