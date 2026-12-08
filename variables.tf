# Inputs. Most are left at their defaults; scripts/range-up.sh sets the scenario
# ones through TF_VAR_<name> environment variables from the saved selection
# (see docs/selector.md). https://developer.hashicorp.com/terraform/language/values/variables
variable "aws_region" {
  type    = string
  default = "us-east-1"
}

variable "aws_availability_zone" {
  type    = string
  default = "us-east-1a"
}

variable "range_ssh_public_key" {
  type      = string
  sensitive = true
  default   = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAAB+AuArhPfWHFeYGITHvN5svbLgCoGZ/+Jn3bXySGLH+lGAyQSdA5/4A3lq1G/Rq4X03lMGcba2uNvlWRfNiOrPstLS0OGJEkG7QhUh4ggrSw8VcZuBvFbfm2c73WkzidI/PQTyMtSzR8mNRo0F0qph6dJzPQJAeHx1aVIO7A9Eb7TnNNF1fh/a/mOkgGo5lRsO0ENj/VEuPRErcXBgjiYItRQAmzz/MlPoGy50CydzIlraok4Z1Zz/osmiXh6T4wkVqim71T7B4WM9Xu/Ngv9+SwuzImSpBWO36vkZN6NlF4Er3MkKQA46WLO58sP65LY4vFAF4H81A2vhorMCHbCkF40FVmrZ90NezADHHLG9vroY1QLww56y0Xw8lbrtM93sQ6SqpJ5KeKZOQCzzdDbnvmflHSiZDZBkI42mF84VsaX2MZGcWJZ+2gjeA/2v7N3JcobAW/W7AeAq9HyAgNsp5Yr8PbNL/9zUnHAwrdJxDfunIoT6JfZiBv6j5BZmBEEBZIEPhWG8SpzzpgWFbXLLxvBl9cGUR9pxeCaPi9jeK5LHgvLfU6HRcWgG1Ev78Kld3GIYb2OUSL0aNEP08nITRW2bF2Zg24e3MTG6HQo496/UypfxZWOXpAgi7kJwsvmefJrkULb1j80Bba+rg69J9YjkhS1g/e5zw== relay@Igloo"
}

variable "ad_domain" {
  description = "DNS name of the Active Directory domain the AD box already hosts"
  type        = string
  default     = "CyberSecurity.Club"
}

variable "samba_password" {
  description = "Override for the Samba share login the workstations use. Empty: RANGE_SMB_PASSWORD from provision/range.env"
  type        = string
  default     = ""
}

variable "scenario_name" {
  description = "Primary scenario (first of scenario_names). Kept for one-tier builds and messages."
  type        = string
  default     = "baseline"
}

variable "scenario_names" {
  description = "Space-separated list of selected scenarios to stack. Each scenario's windows/<box>.ps1 plants are concatenated into one per-box script in the Windows user data. Empty/unset falls back to scenario_name."
  type        = string
  default     = ""
}

variable "ssm_msi_url" {
  description = "URL to download the Amazon SSM agent MSI from (S3 fallback). Empty: agent not installed."
  type        = string
  default     = ""
}

# Which optional boxes to build (scripts/range-up.sh sets these from the selection; docs/options.md).
# A box that is not built costs nothing. Existing builds keep their boxes (the moved blocks below).
variable "enable_kali" {
  description = "The Kali boxes for red people"
  type        = bool
  default     = true
}

variable "kali_count" {
  description = "How many Kali boxes (0 to MAX_KALI in kali-max.env); 1 is the single box of old ranges"
  type        = number
  default     = 1
}

variable "kali_instance_type" {
  description = "Instance size of every Kali box (t2.micro is enough for stock tools; raise it for heavy cracking)"
  type        = string
  default     = "t2.micro"
}

variable "enable_scoring" {
  description = "The scoring and help desk box"
  type        = bool
  default     = true
}

variable "enable_caldera_box" {
  description = "The Caldera box (also hosts the trigger clock)"
  type        = bool
  default     = true
}

variable "enable_windows" {
  description = "The Windows boxes (dc, fs, ws1, ws2): the most expensive part of the range"
  type        = bool
  default     = true
}

variable "spectator_cidrs" {
  description = "Who may open the spectator overview (port 8090). Default: anyone outside the range. Set it to the venue's address range to keep it local."
  type        = list(string)
  default     = ["0.0.0.0/0"]
}

variable "spectator_traffic" {
  description = "The spectator overview traffic view: VPC Flow Logs to a one-day CloudWatch log group the scoring box may read (spectator-traffic.tf). Off by default."
  type        = bool
  default     = false
}

variable "blue_teams" {
  description = "The Blue teams, 'people:network' each, comma separated (network = full, standard or mini), e.g. '4:mini,4:mini'. Empty: one full team."
  type        = string
  default     = ""
}
