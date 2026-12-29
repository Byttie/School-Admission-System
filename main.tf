terraform {
  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 4.0"
    }
  }
}

provider "aws" {
  profile = "Geralt"
  region  = "ap-south-1"
}

# ---------------------------------------------------------------------------
# Existing resources, looked up read-only. They stay managed by the original
# Terraform project; this one cannot change or destroy them.
# ---------------------------------------------------------------------------

data "aws_vpc" "main" {
  tags = {
    Name = "main"
  }
}

data "aws_subnet" "public" {
  vpc_id = data.aws_vpc.main.id
  tags = {
    Name = "public"
  }
}

# Already allows 22 (your IP only), 80 and 443.
data "aws_security_group" "existing" {
  name   = "k8s-single-node-sg"
  vpc_id = data.aws_vpc.main.id
}

data "aws_key_pair" "geralt" {
  key_name = "Geralt"
}

data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }

  filter {
    name   = "virtualization-type"
    values = ["hvm"]
  }
}

# ---------------------------------------------------------------------------
# New instance: the only resource this project creates.
# ---------------------------------------------------------------------------

resource "aws_instance" "school_admission" {
  ami                         = data.aws_ami.ubuntu.id
  instance_type               = "t3.small" # must be x86: the app images are amd64 only
  subnet_id                   = data.aws_subnet.public.id
  vpc_security_group_ids      = [data.aws_security_group.existing.id]
  key_name                    = data.aws_key_pair.geralt.key_name
  associate_public_ip_address = true

  metadata_options {
    http_endpoint = "enabled"
    http_tokens   = "required"
  }

  # The PostgreSQL data lives on this disk and is deleted with the instance.
  root_block_device {
    volume_size           = 20
    volume_type           = "gp3"
    encrypted             = true
    delete_on_termination = true
  }

  # Runs once, on first boot. Log: /var/log/cloud-init-output.log
  user_data = <<-USERDATA
    #!/bin/bash
    set -euo pipefail

    # Install Docker (includes the compose plugin)
    curl -fsSL https://get.docker.com -o /tmp/get-docker.sh
    sh /tmp/get-docker.sh
    systemctl enable --now docker

    # Get the app
    apt-get install -y git
    git clone https://github.com/Byttie/School-Admission-System.git /opt/school-admission
    cd /opt/school-admission

    # Server settings, read by docker-compose.yml. The password is generated
    # here so it never enters git or Terraform state.
    (umask 077; printf 'FRONTEND_PORT=80\nDB_PASSWORD=%s\n' "$(openssl rand -hex 24)" > .env)

    docker compose up -d
  USERDATA

  # A newer Ubuntu AMI would otherwise replace the instance and wipe the
  # database. user_data only runs on first boot, so later edits are ignored too.
  lifecycle {
    ignore_changes = [ami, user_data]
  }

  tags = {
    Name = "school-admission"
  }
}

output "app_url" {
  description = "Open this in the browser a few minutes after apply"
  value       = "http://${aws_instance.school_admission.public_ip}"
}

output "ssh_command" {
  description = "SSH into the instance"
  value       = "ssh -i ~/.ssh/Geralt ubuntu@${aws_instance.school_admission.public_ip}"
}
