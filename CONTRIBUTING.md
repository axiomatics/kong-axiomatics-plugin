# Contributing

Thanks for helping. Issues and pull requests are welcome.

- **Security issues:** never in a public issue; see [SECURITY.md](SECURITY.md).
- **Bugs and ideas:** open an issue with the plugin's and Kong's versions, the plugin settings
  (without secrets) and what you expected.
- **Pull requests:** one change per pull request, with a test. Run before pushing:

  ```bash
  ./test.sh                                   # unit tests (Docker: resty inside the Kong image)
  luacheck kong spec                          # lint (or: docker run --rm -v "$PWD:/src" -w /src pipelinecomponents/luacheck@sha256:91ec3db2100809f8c744e4782a65756b83bced3205dee7e845c4c1c1053f8611 luacheck kong spec)
  docker build -t kong-axiomatics . && (cd examples && docker compose up -d --build && ./smoke-test.sh; docker compose down)
  ```

- **What the plugin sends to ADS** is defined once for every Axiomatics gateway connector in
  [docs/spec/](docs/spec/) (attribute model, settings, fixtures). A change there is a change for all
  connectors: open an issue first.
- **Keep it reviewable:** two files (`schema.lua`, `handler.lua`), the public Kong PDK only, no new
  dependencies beyond what Kong ships.

Pull requests are squash-merged after a review by a code owner ([.github/CODEOWNERS](.github/CODEOWNERS)).
By contributing you agree that your contribution is licensed under the Apache License 2.0.
