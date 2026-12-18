# Service Level Agreement

## 1. Service Scope

### 1.1 Covered services

| Service | Description |
|---|---|
| Website | `https://ascendingmonk.dk` and `https://www.ascendingmonk.dk` |
| Search | Full-text search of indexed pages, on the website (`/`, `/search`) and through the API (`GET /api/search`) |
| User accounts | Registration, log in, log out (including the APIs for these: `api/(login\|register\|logout)`) and password change |
| Weather | Weather forecast page (`/weather`) and API (`GET /api/weather`) |
| About | Information page (`/about`) |

### 1.2 Covered processes

- **Hosting and operation** of the services above on our production environment, a Microsoft Azure virtual machine in a single region.
- **Incident handling** as described in section 3.
- **Data backup** of user accounts and search data, as described in section 2.3.
- **Releases** through our CI/CD pipeline, including automated tests and the ability to roll back to a previous release.

### 1.3 Exclusions

The following are not covered by this agreement, and downtime caused by them does not count against the targets in section 2:

- **Third-party data:** weather data is provided by Open-Meteo, which gives no uptime guarantee for its free service. If Open-Meteo is unavailable, the weather page may show no forecast. The rest of the website is not affected.
- **Scheduled maintenance:** announced at least 48 hours in advance (see section 2.4).
- **Force majeure:** outages of Microsoft Azure, the DNS provider or the internet backbone, and other events outside our reasonable control.
- **Abuse:** traffic that breaks our terms of use, including denial-of-service attacks and automated scraping above fair use.
- **Client-side issues:** problems with the user's own device, browser, network or internet connection.
- **Search content:** the quality, accuracy or completeness of search results and of the pages they link to.

---

## 2. Performance Metrics

### 2.1 Availability

| Metric | Commitment |
|---|---|
| Monthly availability of the website and search | 96.0 % |

96.0 % allows at most about 1 day, 4 hours and 48 minutes of unplanned downtime in a 30-day month. This is more easily stated as 57 minutes and 36 seconds per day.

We will measure this by an external monitor sending `GET https://ascendingmonk.dk/` once a minute. A minute counts as down if the request fails or does not return HTTP `200` within 10 seconds. We will also use that on `GET https://ascendingmonk.dk/seqarch?q=fortran`.

```
Availability (%) = (Total minutes in month − Downtime minutes − Excluded minutes) / (Total minutes in month − Excluded minutes) × 100
```

We deliberately commit to 96.0 %. The service runs on a single virtual machine without failover, and is operated by a small team of newbies. We would rather promise little and keep the promise.

### 2.2 Response time

Measured at our reverse proxy (Nginx), so excluding the user's own network:

| Request | Target (95th percentile, per month) |
|---|---|
| Static pages (`/about`, `/login`, `/register`) | under 300 ms |
| Search page and search API | under 1 second |
| Weather page and weather API | under 4 seconds (depends on Open-Meteo) |

### 2.3 Data durability

| Metric | Commitment |
|---|---|
| Database backup frequency | Every 15 minutes, on the server |
| Off-site backup frequency | Hourly and daily, to Azure Storage |
| Recovery Point Objective | We schedule local database backups as described. After server loss, recovery depends on the latest usable off-site backup. Optimally (in the best case failure scenario) that's one hour of data loss. Data loss may exceed one hour, however, and we do not guarantee a maximum recovery point. |

### 2.4 Scheduled maintenance

- Announced at least 48 hours in advance, on the website.
- At most 12 hours per month in total.

---

## 3. Response and Resolution

### 3.1 Support hours

Monday to Friday, 09:00–16:00 (Danish time), excluding Danish public holidays. Incidents reported outside support hours are handled from the start of the next support period.

Report an incident: [genzmonks-email](mailto:genzmonks@example.com)

### 3.2 Severity levels and targets

| Severity | Definition | First response | Status updates | Target resolution or workaround |
|---|---|---|---|---|
| 1 – Critical | The website is down, user data is exposed or at risk, or no user can log in | 8 support hours | Every 12 support hours | 3 business days |
| 2 – High | A core feature (search, log in, registration) fails for many users, or performance is far below target | 12 support hours | Daily | 7 business days |
| 3 – Medium | A feature fails in part, or a workaround exists | 24 support hours | On change | 10 business days |
| 4 – Low | Cosmetic problems, questions and feature requests | 72 support hours | On change | Next planned release, or declined |

"First response" means a person on the team has confirmed the report and begun investigating. "Resolution" means the service works again, either through a fix or a workaround. A permanent fix may follow later.

### 3.3 How incidents are handled

1. **Detect:** from monitoring (Grafana) or a user report.
2. **Mitigate:** if a release caused the problem, we roll back to the previous working release first, and investigate after. If not, we try a workaround, then a full fix.
3. **Communicate:** for severity 1 and 2, we post the status in repository documentation and update it at the intervals above.
4. **Review:** for every severity 1 incident, we publish a written post-incident report within 14 business days. It covers what happened, the impact, the cause and the actions we are taking.

---

## 4. Security Measures

- **Encryption in transit:** all public traffic uses HTTPS with certificates from Let's Encrypt. Plain HTTP is redirected to HTTPS.
- **Passwords:** stored only as salted bcrypt hashes, never in plain text.
- **Network protection:** the server is behind two firewalls, an Azure Network Security Group and `firewalld` on the host. Only the web ports (80 and 443) are open to the public. SSH access is restricted to the keys of the developers.
- **Database isolation:** the database is reachable only from the application, on an internal Docker network. It is never exposed to the internet.
- **Least privilege:** the application runs as a non-root user, and connects to the database with its own account, which has only the permissions it needs.
- **Secure releases:** every change is reviewed in a pull request and goes through automated tests, linting and security checks before it can be released. Releases are versioned container images tied to a specific commit, so any release can be traced and rolled back.
- **Dependency updates:** Dependabot watches our dependencies, and security updates will be treated as severity 2 incidents.
- **Backups:** encrypted off-site copies of data are kept in Azure Storage.
- **Monitoring and logging:** server health and request logs are sent to Grafana, so we can prevent, detect, and investigate incidents.
- **Breach notification:** if personal data is exposed, we inform affected users, and notify the Danish Data Protection Agency (Datatilsynet) within 72 hours.

---

## 5. Compliance Standards

| Standard | How we meet it |
|---|---|
| Open-Meteo terms of use | Weather data is used for non-commercial purposes only, within Open-Meteo's rate limits, and with attribution on the weather page (CC BY 4.0). |
| GDPR and the Danish Data Protection Act (Databeskyttelsesloven) | **Data we collect:** for user accounts: a username, an email address and a bcrypt hash of the password. For each request: the IP address, browser user agent, referring page and search query and the response which we log to operate and secure the service.<br>**Data processors:** Microsoft Azure (hosting and backups)<br>**Cookies:** we only set a session cookie, which is needed to keep users logged in.<br>**Your rights:** you can ask us to see, correct or delete your personal data, by contacting us at the address in section 3.1. We answer within one month, as GDPR requires.<br>**Breaches:** handled as described in the last point of section 4. |

---

## 6. Compensation

AscendingMonk is a free service, so this agreement offers no compensation. If we miss a target, we will say so, and publish what we are doing to prevent it from happening again.
