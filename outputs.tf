# Values the scripts read back with `terraform output -raw <name>` (the jump box
# and scoring box addresses). Nothing secret belongs here.

output "bastion_public_ip" {
  value = aws_eip.bastion.public_ip
}

output "scoring_public_ip" {
  value = try(aws_eip.scoring[0].public_ip, "")
}

output "spectator_url" {
  description = "Spectator overview: public, read-only, delayed (docs/spectator.md)"
  value       = try("https://${aws_eip.scoring[0].public_ip}:8090", "")
}

output "scoring_private_ip" {
  value = try(aws_instance.scoring[0].private_ip, "")
}

output "spectator_traffic_log_group" {
  description = "The flow log group the spectator traffic view reads; empty when the view is off"
  value       = try(aws_cloudwatch_log_group.spectator_traffic[0].name, "")
}
