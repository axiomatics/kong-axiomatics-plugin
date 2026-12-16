# Writing a retrieval tool for an Axiomatics gateway

For developers of an MCP search tool (RAG) behind a gateway with an Axiomatics plugin. The gateway
asks ADS which documents the caller may read and hands the answer to your tool; your tool applies it
in the vector store's query. Design background: rag.md.

```mermaid
sequenceDiagram
    participant A as Agent
    participant G as Gateway + Axiomatics plugin
    participant ADS as Axiomatics ADS
    participant T as Your search tool
    participant S as Vector store
    A->>G: tools/call search {query}
    G->>ADS: may the caller call this tool?
    ADS-->>G: Permit
    G->>ADS: which documents may it read? (CAQ)
    ADS-->>G: a condition over document attributes
    G->>T: tools/call + params._meta["axiomatics.com/constraint"]
    T->>S: search with the condition as the store's filter
    S-->>T: only permitted documents
    T-->>A: results
```

## The contract

- **Which tools:** only those listed in the plugin's `retrieval_tools` setting get a filter.
- **Where:** `params._meta["axiomatics.com/constraint"]` of the `tools/call` request (the key is the
  plugin's `constraint_meta_key`). The model never sees it; it isn't one of the tool's arguments.
- **What:** ADS's answer to the reverse query, unchanged: `{"response": <condition tree>}`. Sample
  answers: [fixtures/caq/](fixtures/caq/).
- **Document attributes:** the condition names document attributes as the policy does
  (`resource.department`, `resource.level`). Your documents must carry them as metadata
  (`department`, `level`); the SDK strips the `resource.` / `doc.` prefix, `attribute_map` maps other
  names.

## Rules your tool must follow

1. **No filter, no search.** A call without the key didn't come through the gateway: refuse it.
2. **"Deny all" means no results**, not an error the agent retries around.
3. **A condition you can't translate means no search.** Never fall back to an unfiltered search.
   This includes conditions on subject attributes (ADS leaves them in when the gateway didn't send
   them, e.g. a daemon has no `user_id`).
4. **Filter in the store's query**, not after the search: documents never leave the store, and the
   caller still gets `k` results.

## Python: the Axiomatics AI SDK

```python
from axiomatics_ai.rag import UnsupportedVectorStoreError, caq_to_ir, ir_to_filter_kwargs

def search(query: str, meta: dict, store, k: int = 5) -> list:
    constraint = meta.get("axiomatics.com/constraint")
    if constraint is None:
        raise PermissionError("no document filter: call this tool through the gateway")    # rule 1
    result = caq_to_ir(constraint["response"])          # ADS's condition -> a store-neutral tree
    if result.deny_all:
        return []                                       # rule 2
    if result.untranslatable:
        raise PermissionError("the document filter can't be applied")                       # rule 3
    try:
        kwargs = ir_to_filter_kwargs(result.tree, store) if result.tree else {}
    except UnsupportedVectorStoreError as e:
        raise PermissionError(str(e)) from e                                                # rule 3
    return store.similarity_search(query, k=k, **kwargs)                                    # rule 4
```

`store` is a LangChain vector store. Supported (the SDK reuses LangChain's query translators):
Qdrant, Chroma, Pinecone, Weaviate, Elasticsearch, OpenSearch, Milvus, MongoDB Atlas, Redis, AstraDB,
Supabase, Databricks, PGVector (no `<=`/`>=`), in-memory. Not supported: Azure AI Search, Cosmos DB.
Working example: rag_store.py.

## Other languages

No Axiomatics library yet. Translate the condition tree to your store's filter yourself, following
the rules above; the tree's format is ADS's CAQ response (see the samples). A Java port of the SDK's
translation is proposed in rag.md.
