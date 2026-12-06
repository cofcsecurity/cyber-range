# Values the scripts read back with `terraform output -raw <name>` (the jump box
# and scoring box addresses). Nothing secret belongs here.

output "bastion_public_ip" {
  value = aws_eip.bastion.public_ip
}

output "scoring_public_ip" {
  value = aws_eip.scoring.public_ip
}

output "scoring_private_ip" {
  value = aws_instance.scoring.private_ip
}
