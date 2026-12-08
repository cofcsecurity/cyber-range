# Boxes became optional (count): keep the existing ones where they are in state.
moved {
  from = aws_instance.kalione
  to   = aws_instance.kalione[0]
}

moved {
  from = aws_network_interface.kalione_nic
  to   = aws_network_interface.kalione_nic[0]
}

moved {
  from = aws_instance.scoring
  to   = aws_instance.scoring[0]
}

moved {
  from = aws_instance.caldera
  to   = aws_instance.caldera[0]
}

moved {
  from = aws_instance.blue_windows_ad
  to   = module.blue_team["1"].aws_instance.blue_windows_ad[0]
}

moved {
  from = aws_instance.blue_windows_db
  to   = module.blue_team["1"].aws_instance.blue_windows_db[0]
}

moved {
  from = aws_instance.windows-server-1
  to   = module.blue_team["1"].aws_instance.windows-server-1[0]
}

moved {
  from = aws_instance.windows-server-2
  to   = module.blue_team["1"].aws_instance.windows-server-2[0]
}

moved {
  from = aws_eip.scoring
  to   = aws_eip.scoring[0]
}


# Blue became a module (blue-teams.tf): team 1 keeps its boxes where they are in state.
moved {
  from = aws_subnet.blue_subnet
  to   = module.blue_team["1"].aws_subnet.blue_subnet
}

# aws_route_table.blue_routes is the one shared route table again (blue-teams.tf), so it is not moved into team 1's module.

moved {
  from = aws_route_table_association.blue_routes
  to   = module.blue_team["1"].aws_route_table_association.blue_routes
}

moved {
  from = aws_network_acl.blue_subnet_acl
  to   = module.blue_team["1"].aws_network_acl.blue_subnet_acl
}

moved {
  from = aws_security_group.sg_blue_dns
  to   = module.blue_team["1"].aws_security_group.sg_blue_dns
}

moved {
  from = aws_security_group.sg_blue_web
  to   = module.blue_team["1"].aws_security_group.sg_blue_web
}

moved {
  from = aws_security_group.sg_blue_codb
  to   = module.blue_team["1"].aws_security_group.sg_blue_codb
}

moved {
  from = aws_security_group.sg_blue_samba
  to   = module.blue_team["1"].aws_security_group.sg_blue_samba
}

moved {
  from = aws_security_group.sg_blue_mail
  to   = module.blue_team["1"].aws_security_group.sg_blue_mail
}

moved {
  from = aws_security_group.sg_blue_mongo
  to   = module.blue_team["1"].aws_security_group.sg_blue_mongo
}

moved {
  from = aws_network_interface.blue_dns_nic
  to   = module.blue_team["1"].aws_network_interface.blue_dns_nic
}

moved {
  from = aws_network_interface.blue_web_nic
  to   = module.blue_team["1"].aws_network_interface.blue_web_nic
}

moved {
  from = aws_network_interface.blue_CODB_nic
  to   = module.blue_team["1"].aws_network_interface.blue_CODB_nic
}

moved {
  from = aws_network_interface.blue_mail_nic
  to   = module.blue_team["1"].aws_network_interface.blue_mail_nic
}

moved {
  from = aws_network_interface.blue_ubuntu_nic
  to   = module.blue_team["1"].aws_network_interface.blue_ubuntu_nic
}

moved {
  from = aws_instance.blue_dns
  to   = module.blue_team["1"].aws_instance.blue_dns
}

moved {
  from = aws_instance.blue_web
  to   = module.blue_team["1"].aws_instance.blue_web
}

moved {
  from = aws_instance.blue_CODB
  to   = module.blue_team["1"].aws_instance.blue_CODB
}

moved {
  from = aws_instance.blue_ubuntu_mail
  to   = module.blue_team["1"].aws_instance.blue_ubuntu_mail
}

moved {
  from = aws_instance.blue_ubuntu
  to   = module.blue_team["1"].aws_instance.blue_ubuntu
}

moved {
  from = aws_network_interface.blue_COS_nic
  to   = module.blue_team["1"].aws_network_interface.blue_COS_nic[0]
}

moved {
  from = aws_network_interface.blue_win_ad_nic
  to   = module.blue_team["1"].aws_network_interface.blue_win_ad_nic[0]
}

moved {
  from = aws_network_interface.blue_win_db_nic
  to   = module.blue_team["1"].aws_network_interface.blue_win_db_nic[0]
}

moved {
  from = aws_network_interface.ws1
  to   = module.blue_team["1"].aws_network_interface.ws1[0]
}

moved {
  from = aws_network_interface.ws2
  to   = module.blue_team["1"].aws_network_interface.ws2[0]
}

moved {
  from = aws_instance.blue_centos_samba
  to   = module.blue_team["1"].aws_instance.blue_centos_samba[0]
}

