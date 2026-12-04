output "vpc_id" {
  value = aws_vpc.this.id
}

output "vpc_cidr" {
  value = aws_vpc.this.cidr_block
}

output "public_subnet_ids" {
  value = aws_subnet.public[*].id
}

output "private_app_subnet_ids" {
  value = aws_subnet.private_app[*].id
}

output "isolated_data_subnet_ids" {
  value = aws_subnet.isolated_data[*].id
}

output "availability_zones" {
  value = local.azs
}
