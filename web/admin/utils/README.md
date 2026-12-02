# admin/utils

This directory contains admin-specific helper modules such as the logger, media server,
moderation helpers and safe redirects. These stay under `/app/utils` in the admin container.

Shared application helpers live in `web/utils/` and are mounted separately at
`/app/shared-utils`. Admin code that needs a shared helper must import it from
`../shared-utils` (or the corresponding relative path). This keeps the original
`web/utils` relative imports working, including profile-transfer helpers.

The web app and admin panel also share `web/storage` at `/app/storage` for private
profile export and transfer archives.
