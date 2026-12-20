# Inline the document in the Workload

Read the document through the existing GitHub contents client at the commit used for the image
and descriptor. A branch can move after CI finishes. Pinning the read keeps the definition in
step with the build.

Use the endpoint's `schema` field. The [OpenChoreo catalogue provider](https://github.com/openchoreo/backstage-plugins/blob/v1.3.3/plugins/catalog-backend-module-openchoreo/src/provider/OpenChoreoEntityProvider.ts#L866-L880)
creates API entries from these fields. Registering a separate catalogue entity would duplicate
the definition and require another update path.
