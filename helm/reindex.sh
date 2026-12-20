# Regenerates README.md and values.schema.json of every chart from its values.yaml.
# Run it in this directory after changing a values.yaml, then push to main (do not change the
# chart version). Packaging and publishing (helm package, index.yaml) is done by GitHub Actions
# (.github/workflows/helm-charts.yml, helm/publish.sh) on the gh-pages branch.

docker run -it -v "$(pwd)/algorand-relay:/app/data" scholtz2/readme-generator-for-helm:2.7.2 readme-generator -v data/values.yaml -s data/values.schema.json

docker run -it -v "$(pwd)/algorand-participation:/app/data" scholtz2/readme-generator-for-helm:2.7.2 readme-generator -v data/values.yaml -s data/values.schema.json

docker run -it -v "$(pwd)/aramid-relay:/app/data" scholtz2/readme-generator-for-helm:2.7.2 readme-generator -v data/values.yaml -s data/values.schema.json

docker run -it -v "$(pwd)/aramid-participation:/app/data" scholtz2/readme-generator-for-helm:2.7.2 readme-generator -v data/values.yaml -s data/values.schema.json

docker run -it -v "$(pwd)/voimain-participation:/app/data" scholtz2/readme-generator-for-helm:2.7.2 readme-generator -v data/values.yaml -s data/values.schema.json

docker run -it -v "$(pwd)/voimain-relay:/app/data" scholtz2/readme-generator-for-helm:2.7.2 readme-generator -v data/values.yaml -s data/values.schema.json

docker run -it -v "$(pwd)/aramid-indexer:/app/data" scholtz2/readme-generator-for-helm:2.7.2 readme-generator -v data/values.yaml -s data/values.schema.json

docker run -it -v "$(pwd)/voimain-indexer:/app/data" scholtz2/readme-generator-for-helm:2.7.2 readme-generator -v data/values.yaml -s data/values.schema.json

docker run -it -v "$(pwd)/algorand-indexer:/app/data" scholtz2/readme-generator-for-helm:2.7.2 readme-generator -v data/values.yaml -s data/values.schema.json

docker run -it -v "$(pwd)/aramid-soldier:/app/data" scholtz2/readme-generator-for-helm:2.7.2 readme-generator -v data/values.yaml -r data/README.md -s data/values.schema.json

docker run -it -v "$(pwd)/aramid-bridge-web:/app/data" scholtz2/readme-generator-for-helm:2.7.2 readme-generator -v data/values.yaml -r data/README.md -s data/values.schema.json

docker run -it -v "$(pwd)/aramid-explorer:/app/data" scholtz2/readme-generator-for-helm:2.7.2 readme-generator -v data/values.yaml -r data/README.md -s data/values.schema.json
