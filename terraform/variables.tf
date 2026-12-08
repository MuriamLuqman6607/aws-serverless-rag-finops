variable "aws_region" {
  description = "AWS region for Bedrock, s3 Vector, and FinOps resources"
  type = string
  default = "us-east-1"
}

variable "project_prefix" {
    description = "Prefix for naming project resources"
    type = string
    default = "rag-finops"
}

variable "embedding_model_id" {
  description = "Beddrock embedding model ID"
  type = string
  default = "amazon.titan-embed-text-v2:0"
}
