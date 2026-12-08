output "rag_docs_bucket" {
  value = aws_s3_bucket.rag_docs.bucket
}

output "finops_logs_bucket" {
  value = aws_s3_bucket.finops_logs.bucket
}

output "knowledge_base_id" {
  value = aws_bedrockagent_knowledge_base.rag_kb.id
}

output "data_source_id" {
  value = aws_bedrockagent_data_source.rag_s3_source.data_source_id
}

output "lambda_function_name" {
  value = aws_lambda_function.rag_finops_fn.function_name
}

output "athena_workgroup" {
  value = aws_athena_workgroup.finops_wg.name
}

output "glue_database" {
  value = aws_glue_catalog_database.finops_db.name
}