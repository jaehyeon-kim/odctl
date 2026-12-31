from feast import FeatureStore, RepoConfig

# The registry server reads the registry for the client, so the client needs
# no database login. Only the registry is read here; the stores keep Feast's
# defaults, which need no extra beyond remote.
store = FeatureStore(config=RepoConfig(
    project="odctl",
    provider="local",
    registry={"registry_type": "remote", "path": "127.0.0.1:6571"},
    entity_key_serialization_version=3,
))
for view in store.list_feature_views():
    print(view.name)
