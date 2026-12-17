---
title: Troubleshooting
nav_order: 92
---

# Troubleshooting

AirSQL says what went wrong in plain words, followed by the server's own error with its number. Here is what to do
about the common problems.

## A connection fails

The message offers **Try Again**, **Edit Connection…** and this page. When the connection goes through a proxy or an SSH
host, **Test Route** in its settings shows which step fails ([Connections](connections.md)).

| AirSQL says | What to do |
|---|---|
| Can't find the server | Check the host name, and that you are on the right network or VPN. |
| The server refused the connection | Check the port, and that the database server is running. |
| The server didn't answer in time | Check the host name and the port: a firewall may be dropping the connection. |
| The server can't be reached from this network | Turn on the VPN, or connect through an SSH host that can reach the server. |
| The server didn't accept the user name or password | Check both. Through an SSH host, the server sees the SSH host's address, and the account must allow that host. |
| This user may not log in from this computer's address | An administrator can allow it (the account's host part). |
| The server only accepts encrypted connections | Turn on TLS for the connection. |
| The server doesn't offer TLS | Choose **Edit Connection…**, then in the TLS tab set TLS to **Off**, only for a server on this Mac or a network you trust end to end. |
| The server asked for a login method AirSQL doesn't allow on this connection | A PAM or LDAP account: turn on its plain-text login for the connection, with TLS that proves the server. |
| The server blocked this computer after too many failed connections | An administrator can unblock it (`FLUSH HOSTS`). |
| The SSH host lets you log in, but doesn't allow a tunnel to the database (MongoDB) | Ask the SSH host's administrator to allow TCP forwarding to the servers named. Logging in or copying files there doesn't need it, a database connection does. |
| The SSH host can't find a database server by its name, or can't connect to it (MongoDB) | The SSH host must reach every server named. A replica set's members go by the names in its own configuration, whatever the address you typed; to use one server only, turn on **Direct connection**. |
| The servers closed the connection without answering (MongoDB) | Turn on TLS in the TLS tab: a pasted address without `tls=true` turns it off. |
| The server has too many connections open | Close some query tabs (each has a session of its own), or turn on **Query tabs share one session** in the connection's Options. |
| The password has expired | On a read-only or Production connection, change it with the server's own tools. Elsewhere AirSQL [asks for a new one](users.md#an-expired-password). |

## AirSQL asks about the server's certificate

See [Trust a server](trust-a-server.md). If AirSQL warns that a certificate has changed and nobody told you it would,
choose **Cancel** and ask the server's administrator.

## "The connection to the server was lost"

AirSQL doesn't reconnect by itself, because a quiet reconnect would lose an open transaction without telling you.
Reconnect when you are ready. Changes you hadn't committed were rolled back by the server. A query tab that had a
transaction open says how many rows went back, and runs nothing until you press **Open New Session**
([Sessions](console.md#sessions)).

## macOS asks about the local network

To reach a server on your local network, choose **Allow** when macOS asks whether AirSQL may find and connect to
devices on it. If you chose **Don't Allow**: System Settings ▸ Privacy & Security ▸ Local Network, then turn on AirSQL.

## AirSQL doesn't open

It needs macOS 13.1 or later. Downloads from the releases page and Homebrew are notarized and open normally.

## No help pages show

The help is on the web. On a Mac that can't reach it, **Help ▸ AirSQL Help Offline** opens the same text, kept in the app.

## Report a problem

**Help ▸ Report a Problem** opens a form on GitHub with your AirSQL and macOS versions filled in. **Help ▸ Copy
Diagnostics** copies those versions and the client library's (no names, hosts or paths). **AirSQL ▸ About AirSQL**
shows AirSQL's version and the client library's, with links to this site and to the licences of AirSQL and the
libraries in it. The [SQL log](sql-log.md) shows exactly what AirSQL sent: read it before you share any of it, because
it holds your queries.
