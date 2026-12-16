# Spec fixtures

Each `*.yaml` file holds `cases`. A case is an input a connector could see and what it must send ADS.

```yaml
- id: mcp-call-number-typed-by-schema          # stable, unique
  title: what the case shows
  input:
    profile: entra | rfc9068                    # identity profile (attribute-model.md section 2)
    claims: {...}                               # the access token's claims
    kind: mcp-call | mcp-list | a2a | llm-model | llm-tools | llm-calls | retrieval | api
    ...                                         # kind-specific (see spec/reference/axio_spec/mapper.py)
  expect:                                       # one entry per decision asked for ([] = denied, nothing sent)
    - subject:  {attribute: [type, [values]]}
      action:   {name: [string, [tool_invocation]]}
      resource: {tool_name: [string, [transfer_funds]], amount: [double, [40.0]]}
      environment: {...}                        # optional
  # or, for retrieval:
  expect_caq: {providedAttributes: [...], mockedAttributes: [], ...}
```

Comparison is by meaning: attribute order, category layout, `IncludeInResult` and the order of a
MultiRequest's items don't matter; names, types and values do (an `integer` 40 is not a `double` 40.0).

Adding a case: write the input and the expected request by hand from the spec (don't copy an
implementation's output), then run `uv run --package axio-spec pytest spec/reference/tests`.
