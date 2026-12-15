# IAM role for the EC2 instance
resource "aws_iam_role" "role_k8s" {
  name = "${var.cluster_name}-ec2"

  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "ec2.amazonaws.com" }
      Action    = "sts:AssumeRole"
    }]
  })
}

# Permission for SSM
resource "aws_iam_role_policy_attachment" "ssm" {
  role       = aws_iam_role.role_k8s.name
  policy_arn = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore"
}

# Attaches the role to EC2
resource "aws_iam_instance_profile" "profile_k8s" {
  name = "${var.cluster_name}-ec2"
  role = aws_iam_role.role_k8s.name
}

# Firewall for the EC2 instance
resource "aws_security_group" "sg_k8s" {
  name        = "${var.cluster_name}-sg"
  description = "k8s node - no inbound, access via SSM"
  vpc_id      = module.vpc.vpc_id

  # Allow all outbound traffic
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }

  tags = { Name = "${var.cluster_name}-sg" }
}

# Find the latest Ubuntu 24.04 image
data "aws_ami" "ubuntu" {
  most_recent = true
  owners      = ["099720109477"] # Canonical (official Ubuntu)

  filter {
    name   = "name"
    values = ["ubuntu/images/hvm-ssd-gp3/ubuntu-noble-24.04-amd64-server-*"]
  }

  filter {
    name   = "architecture"
    values = ["x86_64"]
  }
}

# The server
resource "aws_instance" "ec2_k8s" {
  ami                         = data.aws_ami.ubuntu.id
  instance_type               = var.instance_type
  subnet_id                   = module.vpc.public_subnets[0]
  vpc_security_group_ids      = [aws_security_group.sg_k8s.id]
  iam_instance_profile        = aws_iam_instance_profile.profile_k8s.name
  associate_public_ip_address = true

  metadata_options {
    http_tokens = "required"
  }

  root_block_device {
    volume_size = 30
    volume_type = "gp3"
  }

  tags = { Name = var.cluster_name }
}

output "instance_id" {
  value = aws_instance.ec2_k8s.id
}