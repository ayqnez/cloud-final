variable "prefix" {
  type = string
}

variable "region" {
  type = string
}

variable "azs" {
  type = list(string)
}

variable "vpc_cidr" {
  type = string
}

variable "nat_instance_type" {
  type = string
}

variable "instance_profile_name" {
  type = string
}
