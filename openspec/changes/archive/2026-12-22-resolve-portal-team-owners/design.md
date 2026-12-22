# Resolve existing owner references

## Keep the stock catalogue location

OpenChoreo 1.3.3, pinned in `versions.env`, already permits Groups from
[`/app/catalog-entities/org.yaml`](https://github.com/openchoreo/backstage-plugins/blob/6d09816f163d0455164ba72cf16054da37ed541f/app-config.production.yaml#L166-L231).
Use the [chart's volume settings](https://github.com/openchoreo/openchoreo/blob/5336791f421b3efb79603b09b8ce0c98e8ef077d/install/helm/openchoreo-control-plane/values.yaml#L3163-L3185)
to mount a read-only ConfigMap directory. A [subPath mount](https://kubernetes.io/docs/concepts/configuration/configmap/#mounted-configmaps-are-updated-automatically)
would miss updates. Seed the [default owner](https://github.com/openchoreo/backstage-plugins/blob/6d09816f163d0455164ba72cf16054da37ed541f/catalog-entities/org.yaml#L1-L19)
before the portal starts. Reinstallation preserves published teams.

[Backstage recommends file locations for examples and tests](https://backstage.io/docs/features/software-catalog/configuration/#local-file-type-file-configurations).
This single-server lab can reuse the existing location without a new service or credentials.
A URL location would require maintaining the full list of stock templates because
[configuration arrays replace earlier arrays](https://backstage.io/docs/conf/writing/#configuration-files).

## Publish names only

Derive [Group entities](https://backstage.io/docs/features/software-catalog/descriptor-format/#kind-group)
from observed managed team namespaces. A team held for its Components still needs its owner
link after its file disappears. Use stable ordering to avoid redundant patches. Restrict
`get` and `patch` to the one ConfigMap. ThunderID remains responsible for membership, which
the [sign-in resolver](https://github.com/openchoreo/backstage-plugins/blob/6d09816f163d0455164ba72cf16054da37ed541f/plugins/auth-backend-module-openchoreo-auth/src/auth.ts#L85-L126)
reads from the identity provider.

The [catalogue module](https://github.com/openchoreo/backstage-plugins/blob/6d09816f163d0455164ba72cf16054da37ed541f/plugins/catalog-backend-module-openchoreo-users/src/module.ts#L20-L27)
skips synchronisation without `thunder.baseUrl`, as observed in the portal log. Setting the
URL alone would leave two issues. The [client](https://github.com/openchoreo/backstage-plugins/blob/6d09816f163d0455164ba72cf16054da37ed541f/plugins/thunder-idp-client-node/src/factory.ts#L140-L158)
takes a static token and the lab's System token expires. The
[provider](https://github.com/openchoreo/backstage-plugins/blob/6d09816f163d0455164ba72cf16054da37ed541f/plugins/catalog-backend-module-openchoreo-users/src/provider/ThunderUserGroupEntityProvider.ts#L306-L319)
expects members in the group list. ThunderID 1.0.1 returns
[basic group records](https://github.com/thunder-id/thunderid/blob/12f517c4384004e360e26eb7eb1ab0501b678bb2/backend/internal/group/model.go#L45-L53)
and lists [members separately](https://github.com/thunder-id/thunderid/blob/12f517c4384004e360e26eb7eb1ab0501b678bb2/api/group.yaml#L441-L470).

## Check the processed catalogue

Read the pinned portal's local SQLite catalogue in read-only mode. Checking only the mounted
file would miss failed ingestion. This avoids storing a browser session for verification but
couples the check to the portal's storage layout. Fail clearly if the layout changes.
