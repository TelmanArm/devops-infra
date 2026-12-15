module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "~> 6.0"

  name = "devops-infra-vpc"
  cidr = "10.0.0.0/16"

  azs            = ["eu-north-1a", "eu-north-1b"]
  public_subnets = ["10.0.1.0/24", "10.0.2.0/24"]

  enable_nat_gateway = false

}
