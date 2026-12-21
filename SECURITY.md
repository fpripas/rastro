# Security policy

Rastro reads files and Git repositories that may come from anyone, so it treats all file and repository content as untrusted. Reports that help keep that promise are very welcome.

## Supported versions
Security fixes land on the `main` branch and target the latest published version. [GitHub Releases](https://github.com/fpripas/rastro/releases/latest)

## Reporting a vulnerability
Please do not open a public issue, pull request or discussion for a security problem.

Report it privately through GitHub: go to the repository's **Security** tab and choose **Report a vulnerability**, or use [this link](https://github.com/fpripas/rastro/security/advisories/new). If that is not available to you, email fpripas@gmail.com with "Rastro security" in the subject.

Include as much of the following as you can:
- What the problem is and what an attacker could achieve.
- Your Rastro release version or source commit and your macOS version.
- Steps to reproduce, ideally with a minimal file or repository that triggers it.
- Any suggested fix or mitigation.

## What to expect
Rastro is maintained by volunteers, so responses are best effort. You will get an acknowledgement, and updates as the report is investigated. Once a fix is available, the advisory will be published with credit to you, unless you prefer to stay anonymous. Please give a reasonable time for a fix before disclosing the issue publicly.

## Scope
Examples of what we consider security issues in Rastro:
- Browsing or previewing that modifies visited files, directories or Git repositories, or creates files in them.
- Changing configuration on the computer, such as Git configuration (global, system or repository), system settings or other apps' preferences, or prompting to install tools.
- Running code during browsing or preview, such as scripts embedded in documents, Git hooks, filters or other repository-configured helpers, or launching external applications without an explicit user action.
- Network requests made while browsing or previewing, including loading remote resources referenced by a document.
- Exposing credentials, such as Git remote URLs shown without redacting embedded passwords or tokens.
- Bypassing macOS permissions or requesting elevated privileges without the user asking.
- Crashes, hangs or memory corruption triggered by a crafted file or repository.

Vulnerabilities in macOS itself or in Apple frameworks should be reported to Apple. If you are not sure whether something is in scope, report it privately anyway.
