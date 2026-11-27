# Test OIDC Identity Provider

A throwaway OIDC identity provider for manually testing trusted publishing
against [`../package-registry`](../package-registry). It mints whatever token
you ask for. **Never use it for anything real.**

## Endpoints

- `GET /.well-known/openid-configuration`: the discovery document
- `GET /.well-known/jwks.json`: the public signing key (ES256, regenerated on every start)
- `POST /token`: mints a signed JWT

```bash
curl -skX POST https://localhost:8001/token \
  -d '{"aud": "https://localhost:8000",
       "sub": "repo:exampleregistry/HelloWorld:ref:refs/tags/1.0.1",
       "claims": {"repository": "exampleregistry/HelloWorld"},
       "expiresIn": 300}'
# → {"token":"eyJ…"}
```

`aud` and `sub` are required. `claims` adds extra string claims; registered
claims (`iss`, `aud`, `sub`, `iat`, `nbf`, `exp`, `jti`) can't be overridden.
`expiresIn` defaults to 300 seconds.

## Running

The provider reuses the registry's localhost certificate, so generate and trust
it first (see the registry README), then:

```bash
swift run OIDCProviderServer   # https://localhost:8001
```

`--port`, `--tls-cert`, and `--tls-key` override the defaults.

## End-to-end trusted publishing

```bash
scripts/publish-with-oidc.sh
```

The script builds and starts the registry and this provider, creates an
account, publishes `exampleregistry.HelloWorld` 1.0.0 with the account token,
trusts this provider for `repo:exampleregistry/HelloWorld:ref:refs/tags/{version}`,
mints a token, and publishes 1.0.1 with `SWIFT_OIDC_TOKEN` using a SwiftPM
built from this repository. Both servers stop when it exits; their logs stay in
the temporary directory it prints. Run `scripts/publish-with-oidc.sh --help`
for the settings.

### By hand

The registry requires an `aud` of `https://localhost:8000` by default.

```bash
# 1. Start both servers.
(cd ../package-registry && swift run PackageRegistryServer) &
swift run OIDCProviderServer &

# 2. Create an account and publish the first release with its token.
TOKEN=$(curl -skX POST https://localhost:8000/users -d '{"email":"mona@example.com"}' | jq -r .token)
(cd ../package-registry/Fixtures && zip -qr /tmp/HelloWorld.zip HelloWorld -x 'HelloWorld/.build/*')
curl -skX PUT https://localhost:8000/exampleregistry/HelloWorld/1.0.0 \
  -H 'Accept: application/vnd.swift.registry.v1+json' \
  -H "Authorization: Bearer $TOKEN" \
  -F 'source-archive=@/tmp/HelloWorld.zip;type=application/zip'

# 3. Trust this provider for tag releases.
curl -skX POST https://localhost:8000/exampleregistry/HelloWorld/oidc/trusted-publishers \
  -H "Authorization: Bearer $TOKEN" \
  -d '{"issuer":"https://localhost:8001","claims":{"sub":"repo:exampleregistry/HelloWorld:ref:refs/tags/{version}"}}'

# 4. Mint an OIDC token, exchange it, and publish 1.0.1.
OIDC=$(curl -skX POST https://localhost:8001/token \
  -d '{"aud":"https://localhost:8000","sub":"repo:exampleregistry/HelloWorld:ref:refs/tags/1.0.1"}' | jq -r .token)
PUBLISH=$(curl -skX POST https://localhost:8000/exampleregistry/HelloWorld/1.0.1/oidc/publish-token \
  -H "Authorization: Bearer $OIDC" | jq -r .publishToken)
curl -skX PUT https://localhost:8000/exampleregistry/HelloWorld/1.0.1 \
  -H 'Accept: application/vnd.swift.registry.v1+json' \
  -H "Authorization: Bearer $PUBLISH" \
  -F 'source-archive=@/tmp/HelloWorld.zip;type=application/zip'
```

Each OIDC token can be exchanged once. Mint a new one per attempt.
