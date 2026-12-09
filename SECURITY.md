# Security policy

Please report vulnerabilities privately through GitHub: on the repository's **Security** tab, choose **Report a vulnerability**. Don't open a public issue.

Only the latest commit on `main` is supported.

## Scope

uplift-connect talks to a desk over Bluetooth LE without pairing or authentication; that is how the Uplift adapter works, and anyone within Bluetooth range can send it the same commands. Reports about that are out of scope. In scope:

- The MCP server or CLI doing something its caller didn't ask for, such as moving the desk outside the requested range
- The menu-bar app's height log (`~/Library/Application Support/uplift-connect/desk.db`) being written or read outside your user account
- Vulnerable dependencies, or weaknesses in the build or CI workflows
