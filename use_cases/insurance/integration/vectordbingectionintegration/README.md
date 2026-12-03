# vectordbingectionintegration

One-shot local script — **not a deployed service**. Run it by hand whenever
you need to (re-)inject `resources/HealthGuard-Insurance-Policy.md` into
Pinecone as vectors, for `insurance_agent`'s RAG queries to retrieve against.

```bash
# Config.toml (gitignored) needs: pineconeKey, pineconeOpenAiProviderURL (= credentials.json pinecone.url),
# pineconeURL (same), openAIKey, and enableIngestion = true
bal run
# then set enableIngestion = false again so a re-run can't duplicate vectors
```

The index must be a Pinecone serverless index with dimension 1536 (text-embedding-3-small), metric cosine.
On a fresh install the clean-deployment skill does this in its pre-flight (§-0.5, step 2b).

## Embedding provider

**Currently: OpenAI provider** (`openaiEmbeddingprovider` in `connections.bal`,
feeding `aiVectorknowledgebase` backed by `pineconeOpenAiProviderURL`) — this
is the path `automation.bal` and `main.bal` now call.

---

## Change log — what was commented out / added (and how to revert)

### `config.bal`

| Line | Change | Detail |
|------|--------|--------|
| +4 | **ADDED** | `configurable string pineconeOpenAiProviderURL` — new configurable for the OpenAI-backed Pinecone index URL. **To revert**: remove this line. |

---

### `connections.bal`

| Lines | Change | Detail |
|-------|--------|--------|
| 3–4 | **COMMENTED-OUT** | `final ai:VectorKnowledgeBase aiVectorknowledgebase = new (pineconeVectorstore, openaiEmbeddingprovider);` — the old definition that used `pineconeURL` (OpenAI dims). |
| 6–8 | **ADDED** | New `pineconeOpenAiVectorstore` backed by `pineconeOpenAiProviderURL`, and `aiVectorknowledgebase` built from it with `openaiEmbeddingprovider`. |
| 11–13 | **COMMENTED-OUT** | `pineconeWso2AiProviderVectorstoreResult`, `aiWso2embeddingprovider`, and `pineconeWso2aiVectorknowledgebaseResult` — the entire WSO2 embedding provider chain. |
| 14–15 | **COMMENTED-OUT** | `ai:Wso2ModelProvider aiWso2modelproviderNew` — WSO2 chat model provider. |
| 17–18 | **ADDED** | `openai:ModelProvider openaiModelprovider` — OpenAI chat model provider using `GPT_4O`. |

**To revert `connections.bal` to WSO2 provider:**
1. Uncomment lines 11–13 (the three WSO2 declarations).
2. Uncomment line 14–15 (`aiWso2modelproviderNew`).
3. Remove or comment out lines 6–8 (the new OpenAI `pineconeOpenAiVectorstore` + `aiVectorknowledgebase`).
4. Remove or comment out lines 17–18 (`openaiModelprovider`).
5. Uncomment line 3–4 (the original `aiVectorknowledgebase` definition) — or leave it commented if you keep the new one.

---

### `automation.bal`

| Lines | Change | Detail |
|-------|--------|--------|
| +3 | **ADDED** | `log:printInfo("All data read by aiTextdataloader successfully.")` — info log after `load()`. |
| +5 | **ADDED** | `check aiVectorknowledgebase.ingest(...)` — OpenAI provider ingest call. |
| +6 | **COMMENTED-OUT** | `check pineconeWso2aiVectorknowledgebaseResult.ingest(...)` — WSO2 provider ingest call. |
| +8 | **ADDED** | `log:printInfo("All data uploaded to the vector DB successfully.")` — info log after ingest. |

**To revert `automation.bal` to WSO2 provider:**
1. Remove the two `log:printInfo` lines (or keep them — they work with either provider).
2. Comment out `check aiVectorknowledgebase.ingest(...)`.
3. Uncomment `check pineconeWso2aiVectorknowledgebaseResult.ingest(...)`.

---

### `main.bal`

| Lines | Change | Detail |
|-------|--------|--------|
| +3 | **COMMENTED-OUT** | `check pineconeWso2aiVectorknowledgebaseResult.retrieve(...)` — WSO2 provider retrieve call. |
| +5 | **ADDED** | `check aiVectorknowledgebase.retrieve(...)` — OpenAI-backed retrieve call. |
| +8 | **COMMENTED-OUT** | `check aiWso2modelproviderNew->generate(...)` — WSO2 model provider generate call. |
| +10 | **ADDED** | `check openaiModelprovider->generate(...)` — OpenAI model provider generate call. |

**To revert `main.bal` to WSO2 provider:**
1. Uncomment `check pineconeWso2aiVectorknowledgebaseResult.retrieve(...)`.
2. Comment out `check aiVectorknowledgebase.retrieve(...)`.
3. Uncomment `check aiWso2modelproviderNew->generate(...)`.
4. Comment out `check openaiModelprovider->generate(...)`.

---

## Config.toml keys required for OpenAI provider path

```toml
pineconeKey          = "..."
pineconeOpenAiProviderURL = "https://<your-openai-dims-index>.svc.pinecone.io"
openAIKey            = "sk-..."
enableIngestion      = "true"
```

> **Note:** `pineconeOpenAiProviderURL` must point at a Pinecone index whose
> dimensions match OpenAI's `text-embedding-3-small` (1536). This is a
> *separate* index from the one `pineconeWso2ProviderURL` points at.
