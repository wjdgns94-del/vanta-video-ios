#!/bin/sh
# Run before making the repo public: scans working tree AND full git history.
set -e
gitleaks dir . --no-banner --redact
gitleaks git . --no-banner --redact
echo "secret scan clean"
