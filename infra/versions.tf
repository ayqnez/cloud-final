terraform {
  required_version = ">= 1.9"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "~> 5.80"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    tls = {
      source  = "hashicorp/tls"
      version = "~> 4.0"
    }
  }

  # State stays local and out of Git (*.tfstate is ignored): it contains the
  # generated passwords. Learner Lab sessions are short-lived, so the state file
  # is kept on the author's laptop only. In a regular account use instead:
  # backend "s3" {
  #   bucket       = "ci-ayan-kassen-6280-tfstate"
  #   key          = "club-events/terraform.tfstate"
  #   region       = "us-east-1"
  #   encrypt      = true
  #   use_lockfile = true
  # }
}

provider "aws" {
  region = var.region

  default_tags {
    tags = {
      Project = var.resource_prefix
      App     = var.app_name
      Owner   = var.owner
    }
  }
}

# Learner Lab denies dlm:TagResource, so the snapshot policy is created with
# a provider that adds no default tags.
provider "aws" {
  alias  = "untagged"
  region = var.region
}
