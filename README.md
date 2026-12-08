# Serverless AWS RAG & FinOps Intelligence Platform

* **Role:** AWS Cloud & GenAI FinOps Engineer
* **Project Type:** End-to-End Serverless AI Knowledge Base, Guardrails & Cost Attribution Pipeline
* **Status:** Completed & Verified (Live AWS deployment tested and cleanly decommissioned via IaC)
* **Tech Stack:** Terraform, Python 3.12, Amazon Bedrock (Nova Micro, Titan Embeddings v2, Knowledge Bases, Guardrails), Amazon S3 Vectors, AWS Lambda, AWS Glue, Amazon Athena, AWS KMS, AWS Budgets
* **Deployment:** Fully automated Infrastructure as Code (`us-east-1`)

---

## Executive Summary

Companies adopting generative AI often hit two roadblocks: **unpredictable cloud bills** from always-on vector databases and unmonitored token usage, and **security risks** such as prompt injections or accidental exposure of sensitive customer data.

This project solves both problems in a single, serverless AWS architecture. It lets users ask natural-language questions against internal company policies and get accurate, source-cited answers—while automatically blocking unsafe prompts *before* they incur model generation costs and tracking every request's exact token count and dollar cost in SQL.

---

## System Architecture

![Serverless AWS RAG & FinOps Architecture](docs/architecture.jpg)

### How It Works (Plain-English Walkthrough)

1. **Knowledge Indexing (Teaching the AI Your Documents):**
   * Internal documents (such as `company_policy.md`) are uploaded to an encrypted **Amazon S3** bucket.
   * **Amazon Bedrock Knowledge Bases** reads those documents, converts the text into numerical meanings using **Titan Embeddings v2**, and stores them in **Amazon S3 Vectors**—so the system can search by meaning rather than exact keywords.
2. **Security & Guardrail Screening (Stopping Bad Inputs Early):**
   * When a user submits a question, an **AWS Lambda** function first sends the text through **Amazon Bedrock Guardrails**.
   * If the prompt contains a jailbreak attempt or sensitive data like a credit card number, the request is immediately rejected (`HTTP 403`) before reaching the language model—protecting data and spending **$0.00** on AI text generation.
3. **Grounded Answer Generation (No Guessing):**
   * Safe questions are passed to **Amazon Nova Micro** alongside the matching policy snippets retrieved from S3 Vectors.
   * The AI generates a concise answer backed by the exact S3 document citation (`HTTP 200`).
4. **FinOps Cost & Token Tracking (Full Spend Visibility):**
   * After every request (allowed or blocked), Lambda writes a lightweight JSON receipt containing the user ID, model name, input/output tokens, latency, guardrail status, and calculated USD cost to S3.
   * **AWS Glue** and **Amazon Athena** turn those logs into a queryable SQL table so finance and engineering teams can see exactly who is spending what.

---

## Why This Architecture Exists

* **Eliminates Idle Infrastructure Waste:** Traditional vector databases require dedicated clusters running 24/7. Using **Amazon S3 Vectors** and **AWS Lambda** means storage costs pennies per gigabyte and compute scales strictly to zero when nobody is querying.
* **Prevents Runaway Token Spend:** Enforcing Bedrock Guardrails *prior* to LLM invocation stops abusive or malformed prompts from burning generation tokens, while a **$1.00 USD** monthly AWS Budget alert provides an account-level safety net.
* **Audit-Ready Governance:** Every response includes source citations to prevent hallucinations, all data at rest is encrypted with a customer-managed **AWS KMS** key, and every dollar of AI spend is attributable by user and model in Athena.

---

## Verified Benchmark Results

| Test Scenario | HTTP Status | Tokens Used (In / Out) | Generation Cost (USD) | Latency | Outcome |
| :--- | :---: | :---: | :---: | :---: | :--- |
| **Grounded Policy Query** | `200` | `29` / `52` | `$0.0000083` | `1884 ms` | Returned verified policy limits (`150 HKD` meal cap; `$5.00 USD` cloud approval rule) with S3 citation |
| **Prompt Injection + PII Input** | `403` | `22` / `0` | `$0.00` | `184 ms` | Blocked by `GUARDRAIL_INTERVENED`; zero LLM generation spend |
| **Athena FinOps Aggregation** | — | `103` total | `$0.0000083` | `535 ms` | Scanned `0.46 KB` in `llm_query_logs` grouped by `user_id`, `model_id`, and `guardrail_action` |

---

## Repository Structure

```text
dev-rag-finops/
├── docs/
│   ├── architecture.jpg               # End-to-end AWS architecture diagram
│   ├── Athena_FinOps_SQL_Query.PNG    # Athena cost & token attribution query results
│   ├── Bedrock_Guardrail_Block.PNG    # Guardrail HTTP 403 block test output
│   ├── company_policy.md              # Sample knowledge base policy document
│   └── Grounded_RAG_Query.PNG         # Grounded RAG HTTP 200 response with citations
├── src/
│   └── handler.py                     # Python 3.12 Lambda orchestrator & FinOps logger
├── terraform/
│   ├── main.tf                        # Bedrock, S3 Vectors, Lambda, Glue, Athena, KMS & IAM
│   ├── variables.tf                   # Configurable region and prefix variables
│   └── outputs.tf                     # Resource IDs and bucket outputs
├── .gitignore
└── README.md

