aws_region   = "eu-north-1"
project_name = "metrics-demo"
vpc_cidr     = "10.0.0.0/16"
db_password = "YourStrongPassword123!"
instance_type        = "t3.micro"
asg_min_size         = 1
asg_max_size         = 3
asg_desired_capacity = 2