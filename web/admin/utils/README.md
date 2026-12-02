# admin/utils

This directory contains admin-specific helper modules (for example, the admin logger).

Shared application helpers live in `web/utils/`. Docker Compose mounts that directory at
`/utils` inside the admin container; the admin entry point imports the shared environment
validator through `../utils/validateEnv`. Keep shared helpers in `web/utils/` rather than
copying them into this directory.
