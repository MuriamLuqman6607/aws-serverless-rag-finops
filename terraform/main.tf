terraform {
  required_version = ">= 1.5.0"
  required_providers {
    aws = {
      source = "hashicorp/aws"
      version = "~> 6.22"
    }
    random = {
      source = "hashicorp/random"
      version = "~> 3.6"
    }
  }
}

provider "aws" {
  region = var.aws_region
  profile = "rag-finops"
}

data "aws_caller_identity" "current" {}

resource "random_id" "suffix" {
  byte_length = 3
}

# 01. KMS Key for encryption at rest 
resource "aws_kms_key" "finops_key" {
  description = "KMS key for ${var.project_prefix} RAG docs and FinOps logs"
  enable_key_rotation = true
  deletion_window_in_days = 7
}

# 02. S3 Bucket for RAG source documents
resource "aws_s3_bucket" "rag_docs" {
  bucket = "${var.project_prefix}-docs-${random_id.suffix.hex}"
  force_destroy = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "rag_docs_enc" {
  bucket = aws_s3_bucket.rag_docs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "aws:kms"
      kms_master_key_id = aws_kms_key.finops_key.arn
    }
  }
}

# 03. S3 Bucket for FinOps query/token logs
resource "aws_s3_bucket" "finops_logs" {
  bucket = "${var.project_prefix}-logs-${random_id.suffix.hex}"
  force_destroy = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "finops_logs_enc" {
  bucket = aws_s3_bucket.finops_logs.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "aws:kms"
      kms_master_key_id = aws_kms_key.finops_key.arn
    }
  }
}

# 04. S3 Vectors Bucket & Index (low-cost vector store, no always-on OpenSearch fee)
resource "aws_s3vectors_vector_bucket" "vectors" {
  vector_bucket_name = "${var.project_prefix}-vec-${random_id.suffix.hex}"
}

resource "aws_s3vectors_index" "vectors_index" {
  index_name = "${var.project_prefix}-idx"
  vector_bucket_name = aws_s3vectors_vector_bucket.vectors.vector_bucket_name
  data_type = "float32"
  dimension = 256
  distance_metric = "cosine"
}

# 05. IAM Role for Bedrock Knowledge Base
data "aws_iam_policy_document" "bedrock_kb_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type = "Service"
      identifiers = ["bedrock.amazonaws.com"]
    }
    condition {
      test = "StringEquals"
      variable = "aws:SourceAccount"
      values = [data.aws_caller_identity.current.account_id]
    }
  }
}

resource "aws_iam_role" "bedrock_kb_role" {
  name = "${var.project_prefix}-kb-role-${random_id.suffix.hex}"
  assume_role_policy = data.aws_iam_policy_document.bedrock_kb_trust.json
}

data "aws_iam_policy_document" "bedrock_kb_permissions" {
  statement {
    sid = "S3DocsRead"
    actions = ["s3:GetObject", "s3:ListBucket"]
    resources = [
      aws_s3_bucket.rag_docs.arn,
      "${aws_s3_bucket.rag_docs.arn}/*"
    ]
  }
  statement {
    sid = "InvokeEmbeddingModel"
    actions= ["bedrock:InvokeModel"]
    resources = ["arn:aws:bedrock:${var.aws_region}::foundation-model/${var.embedding_model_id}"]
  }
  statement {
    sid= "S3VectorsAccess"
    actions = ["s3vectors:*"]
    resources = [
      aws_s3vectors_vector_bucket.vectors.vector_bucket_arn,
      "${aws_s3vectors_vector_bucket.vectors.vector_bucket_arn}/*"
    ]
  }
  statement {
    sid = "KmsAccess"
    actions = ["kms:Decrypt", "kms:Encrypt", "kms:GenerateDataKey"]
    resources = [aws_kms_key.finops_key.arn]
  }
}

resource "aws_iam_role_policy" "bedrock_kb_policy" {
  name = "${var.project_prefix}-kb-policy"
  role = aws_iam_role.bedrock_kb_role.id
  policy = data.aws_iam_policy_document.bedrock_kb_permissions.json
}

# 06. Bedrock Knowledge Base backed by S3 Vectors
resource "aws_bedrockagent_knowledge_base" "rag_kb" {
  name = "${var.project_prefix}-kb-${random_id.suffix.hex}"
  role_arn = aws_iam_role.bedrock_kb_role.arn

knowledge_base_configuration {
    type = "VECTOR"
    vector_knowledge_base_configuration {
      embedding_model_arn = "arn:aws:bedrock:${var.aws_region}::foundation-model/${var.embedding_model_id}"
      embedding_model_configuration {
        bedrock_embedding_model_configuration {
          embedding_data_type = "FLOAT32"
          dimensions          = 256
        }
      }
    }
  }

  storage_configuration {
    type = "S3_VECTORS"
    s3_vectors_configuration {
      index_arn = aws_s3vectors_index.vectors_index.index_arn
    }
  }

  depends_on = [aws_iam_role_policy.bedrock_kb_policy]
}

resource "aws_bedrockagent_data_source" "rag_s3_source" {
  name = "${var.project_prefix}-s3-source"
  knowledge_base_id = aws_bedrockagent_knowledge_base.rag_kb.id

  data_source_configuration {
    type = "S3"
    s3_configuration {
      bucket_arn = aws_s3_bucket.rag_docs.arn
    }
  }
}

# 07. Bedrock Guardrail (PII redaction + prompt attack protection)
resource "aws_bedrock_guardrail" "rag_guardrail" {
  name                      = "${var.project_prefix}-guardrail-${random_id.suffix.hex}"
  blocked_input_messaging   = "Request blocked by security guardrail: sensitive data or policy override detected."
  blocked_outputs_messaging = "Response blocked by security guardrail."

  content_policy_config {
    filters_config {
      type            = "PROMPT_ATTACK"
      input_strength  = "HIGH"
      output_strength = "NONE"
      input_action    = "BLOCK"
      output_action   = "NONE"
      input_enabled   = true
      output_enabled  = false
    }
  }

  sensitive_information_policy_config {
    pii_entities_config {
      type           = "CREDIT_DEBIT_CARD_NUMBER"
      action         = "BLOCK"
      input_action   = "BLOCK"
      output_action  = "BLOCK"
      input_enabled  = true
      output_enabled = true
    }
    pii_entities_config {
      type           = "EMAIL"
      action         = "ANONYMIZE"
      input_action   = "ANONYMIZE"
      output_action  = "ANONYMIZE"
      input_enabled  = true
      output_enabled = true
    }
  }
}

# 08. Glue Catalog Database & Table + Athena Workgroup for FinOps cost queries
resource "aws_glue_catalog_database" "finops_db" {
  name = "rag_finops_db_${random_id.suffix.hex}"
}

resource "aws_glue_catalog_table" "finops_logs_table" {
  name          = "llm_query_logs"
  database_name = aws_glue_catalog_database.finops_db.name
  table_type    = "EXTERNAL_TABLE"

  parameters = {
    "classification"  = "json"
    "EXTERNAL"        = "TRUE"
  }

  storage_descriptor {
    location      = "s3://${aws_s3_bucket.finops_logs.bucket}/logs/"
    input_format  = "org.apache.hadoop.mapred.TextInputFormat"
    output_format = "org.apache.hadoop.hive.ql.io.IgnoreKeyTextOutputFormat"

    ser_de_info {
      serialization_library = "org.openx.data.jsonserde.JsonSerDe"
    }

    columns {
      name = "timestamp"
      type = "string"
    }
    columns {
      name = "user_id"
      type = "string"
    }
    columns {
      name = "model_id"
      type = "string"
    }
    columns {
      name = "input_tokens"
      type = "int"
    }
    columns {
      name = "output_tokens"
      type = "int"
    }
    columns {
      name = "cost_usd"
      type = "double"
    }
    columns {
      name = "latency_ms"
      type = "int"
    }
    columns {
      name = "guardrail_action"
      type = "string"
    }
  }
}

resource "aws_athena_workgroup" "finops_wg" {
  name = "${var.project_prefix}-wg-${random_id.suffix.hex}"
  force_destroy = true
  configuration {
    enforce_workgroup_configuration = true
    result_configuration {
      output_location = "s3://${aws_s3_bucket.finops_logs.bucket}/athena-results/"
      encryption_configuration {
        encryption_option = "SSE_KMS"
        kms_key_arn       = aws_kms_key.finops_key.arn
      }
    }
  }
}

# 09. IAM Role + Lambda Function for RAG + Guardrail + FinOps Telemetry
data "aws_iam_policy_document" "lambda_trust" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "rag_lambda_role" {
  name               = "${var.project_prefix}-lambda-role-${random_id.suffix.hex}"
  assume_role_policy = data.aws_iam_policy_document.lambda_trust.json
}

data "aws_iam_policy_document" "rag_lambda_permissions" {
  statement {
    sid     = "CloudWatchLogs"
    actions = ["logs:CreateLogGroup", "logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["arn:aws:logs:${var.aws_region}:${data.aws_caller_identity.current.account_id}:*"]
  }
  statement {
    sid     = "BedrockRagAndGuardrail"
    actions = [
      "bedrock:RetrieveAndGenerate",
      "bedrock:Retrieve",
      "bedrock:InvokeModel",
      "bedrock:ApplyGuardrail"
    ]
    resources = ["*"]
  }
  statement {
    sid     = "FinopsLogWrite"
    actions = ["s3:PutObject", "s3:GetObject"]
    resources = [
      "${aws_s3_bucket.finops_logs.arn}/*",
      "${aws_s3_bucket.rag_docs.arn}/*"
    ]
  }
  statement {
    sid       = "KmsAccess"
    actions   = ["kms:Decrypt", "kms:Encrypt", "kms:GenerateDataKey"]
    resources = [aws_kms_key.finops_key.arn]
  }
}

resource "aws_iam_role_policy" "rag_lambda_policy" {
  name   = "${var.project_prefix}-lambda-policy"
  role   = aws_iam_role.rag_lambda_role.id
  policy = data.aws_iam_policy_document.rag_lambda_permissions.json
}

data "archive_file" "lambda_zip" {
  type        = "zip"
  source_file = "${path.module}/../src/handler.py"
  output_path = "${path.module}/lambda_handler.zip"
}

resource "aws_lambda_function" "rag_finops_fn" {
  filename         = data.archive_file.lambda_zip.output_path
  source_code_hash = data.archive_file.lambda_zip.output_base64sha256
  function_name    = "${var.project_prefix}-query-${random_id.suffix.hex}"
  role             = aws_iam_role.rag_lambda_role.arn
  handler          = "handler.lambda_handler"
  runtime          = "python3.12"
  timeout          = 30

  environment {
    variables = {
      KNOWLEDGE_BASE_ID = aws_bedrockagent_knowledge_base.rag_kb.id
      MODEL_ARN         = "arn:aws:bedrock:${var.aws_region}::foundation-model/amazon.nova-micro-v1:0"
      GUARDRAIL_ID      = aws_bedrock_guardrail.rag_guardrail.guardrail_id
      GUARDRAIL_VERSION = "DRAFT"
      FINOPS_BUCKET     = aws_s3_bucket.finops_logs.bucket
      AWS_REGION_NAME   = var.aws_region
    }
  }

  depends_on = [aws_iam_role_policy.rag_lambda_policy]
}

