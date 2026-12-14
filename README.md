# Deploy and Host DefectDojo on Railway

[![Deploy on Railway](https://railway.com/button.svg)](https://railway.com/deploy/defectdojo-server?referralCode=sLjDXb&utm_medium=integration&utm_source=button&utm_campaign=defectdojo)

[DefectDojo](https://github.com/DefectDojo/django-DefectDojo) is OWASP's open-source vulnerability management and DevSecOps platform: import results from more than 200 security tools (ZAP, Burp, Trivy, Semgrep, Snyk, Nessus, SonarQube, Dependency-Check and many more), deduplicate the findings across scans, track them per product and engagement with SLAs, risk acceptances and Jira sync, and report on them. This template runs the official images, pinned to a release, on their own Postgres and Redis, and creates your admin account on the first boot.

## About Hosting DefectDojo

- **Yours from the first second.** The admin account is created from `DD_ADMIN_USER` and the generated `DD_ADMIN_PASSWORD` on the first boot. DefectDojo has no sign-up page, and the template never falls back to a default or log-printed password.
- **Four services.** DefectDojo (the web app with its API, which also applies migrations), a Worker (Celery with the beat scheduler: deduplication, SLA and alert jobs, Jira sync), Postgres and Redis. The CSS and JavaScript from upstream's nginx image are built into the web image and served by uWSGI, so there is no separate nginx service.
- **Files kept.** Uploaded files (finding images, attachments, risk acceptance proofs, threat models) sit on a volume on the DefectDojo service; everything else is in Postgres.
- **Secrets generated.** The Django secret key, the key that encrypts saved tool and Jira credentials, the admin password, and the Postgres and Redis passwords are generated at deploy. Upstream's compose file ships public defaults for the first two; the template refuses to start on them.
- **HTTPS-aware.** DefectDojo trusts Railway's proxy, so sign-in works over https with Secure cookies, and it only answers to your own host names.
- **A clear page instead of a crash loop.** If a secret is missing or short, the database or Redis address is malformed or unreachable, or the service has too little memory, the domain shows a page that says what to fix.

## Common Use Cases

- One place for the results of every scanner a team runs: SAST, DAST, SCA, container and cloud scans
- Upload scan reports from CI (GitHub Actions, GitLab CI, Jenkins) through the API and track only what is new
- Vulnerability programs with SLAs, risk acceptance and reports for audits
- Pentest engagements: findings, notes and evidence per product and test

## Dependencies for DefectDojo Hosting

- Postgres (included)
- Redis (included)

### Deployment Dependencies

- [DefectDojo on GitHub](https://github.com/DefectDojo/django-DefectDojo)
- [DefectDojo documentation](https://docs.defectdojo.com/)
- [Template source on GitHub](https://github.com/two-workspaces/defectdojo)

### Implementation Details

**Sign in.** Wait for the first deploy (the first boot creates the schema and loads DefectDojo's initial data, about a minute), open the DefectDojo service's domain and sign in with `DD_ADMIN_USER` and `DD_ADMIN_PASSWORD` from its **Variables** tab. These are read only while the database has no accounts: change the password later in DefectDojo under your profile.

**Import scans.** Create a product, open it and use **Findings > Import Scan Results**, or upload from CI with the API: create an API key under your profile (**API v2 Key**) and POST the report to `/api/v2/import-scan/` or `/api/v2/reimport-scan/` with `Authorization: Token <key>`. The API is documented at `/api/v2/oa3/swagger-ui/`.

**Custom domain.** Add it to the DefectDojo service, add it to `DD_ALLOWED_HOSTS` (comma-separated), set `DD_SITE_URL` to `https://your-domain` and redeploy. DefectDojo answers 400 Bad Request on host names it doesn't know.

**Email.** Notifications by email need an SMTP server: set `DD_EMAIL_URL` (for example `smtp+tls://user:password@smtp.example.com:587`) on both DefectDojo and Worker. Railway opens outbound SMTP on the Pro plan only; Slack, Microsoft Teams and webhook notifications work on any plan.

**Memory.** Measured on Railway with every service capped at 0.5 GB and one vCPU: DefectDojo sits at about 0.2 GB at rest (one uWSGI process with four threads), the Worker at about 0.23 GB, Postgres at about 0.1 GB and Redis under 0.01 GB, so all four fit the 0.5 GB per-service limit of Railway's Free plan. Under that cap a 25 MB scan report with 14,000 findings imported in under four minutes with the web service peaking at 0.46 GB, and six people browsing at once were all served, though one vCPU makes pages take a second or two under load. With 1 GB or more the web service runs two uWSGI processes (about 0.45 GB after some use), and a process that has grown during a large import is replaced once it finishes. Below 400 MB (DefectDojo) or 300 MB (Worker) the service says what to change instead of being killed. Every sign-in check uses Argon2 with 100 MB of memory; the template runs them one at a time per process, so a burst of sign-in attempts can't push the service out of memory.

**Upgrades.** The template pins a DefectDojo release. Each new release is tested and pushed to the template's repository, and Railway offers it to your deploys as an update; the DefectDojo service applies new migrations on its next boot and the Worker waits for them.

## Why Deploy DefectDojo on Railway?

Railway is a singular platform to deploy your infrastructure stack. Railway will host your infrastructure so you don't have to deal with configuration, while allowing you to vertically and horizontally scale it.

By deploying DefectDojo on Railway, you are one step closer to supporting a complete full-stack application with minimal burden. Host your servers, databases, AI agents, and more on Railway.

---

DefectDojo is a trademark of DefectDojo, Inc.; this is an independent community template, not an official DefectDojo product and not affiliated with DefectDojo, Inc. or OWASP. DefectDojo is licensed under BSD-3-Clause; the template's own files are MIT.
