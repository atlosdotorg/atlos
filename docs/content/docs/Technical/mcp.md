---
title: MCP
description: Connect AI assistants to Atlos.
type: docs
sidebar:
  open: true
weight: 2
---

Atlos supports the [Model Context Protocol](https://modelcontextprotocol.io) (MCP), which lets investigators connect AI assistants like Claude to their projects. A connected assistant can search and read incidents. If you allow it, it can also comment on incidents, create them, and edit them.

There are two ways to connect an assistant: with your Atlos account or with a project's API token.

{{< callout type="info" >}}
If you self-host Atlos, MCP is off by default. To turn it on, set the `MCP_ENABLED` environment variable to `true`. Replace `platform.atlos.org` with your own domain in the instructions below.
{{< /callout >}}

## Connect with your Atlos account
To connect an assistant that supports signing in, like Claude or Cursor:
1. In your assistant's settings, add Atlos as a custom connector or MCP server with the URL `https://platform.atlos.org/mcp`. Your assistant will open Atlos in your browser.
2. Log in to Atlos, if you aren't already logged in.
3. Select what the assistant can do: read; read and comment; or read, comment, and edit.
4. Click **Connect**.

![The page for connecting an assistant to Atlos.](mcp-connect.png)
<p style="text-align: center; margin: 0px; color: grey; font-size:12px;"><i>Atlos shows what an assistant will be able to do in each of your projects before you connect it.</i></p>

To connect Claude Code, run this command, then run `/mcp` inside Claude Code and select Atlos to sign in:
```bash
claude mcp add --transport http atlos https://platform.atlos.org/mcp
```

### What an assistant can access
An assistant can work in all of your projects, including projects you join later. It can never do more than you can. The most it can do in a project depends on your role there:

| Your role | What an assistant can do |
|---|---|
| Owner, Manager, or Editor | Read, comment, and edit |
| Viewer | Read and comment |
| Data-only viewer | Read incidents, but not the feed |

If your role changes, the assistant's access changes with it. If you're removed from a project, the assistant loses access to that project.

### How an assistant's changes appear
An assistant's comments and edits appear in the [feed](/incidents/comments-and-the-feed/) under your name, along with the name of the assistant.

![Changes made by an assistant in an incident's feed.](mcp-feed.png)
<p style="text-align: center; margin: 0px; color: grey; font-size:12px;"><i>Changes made through an assistant are marked in the feed.</i></p>

### Disconnect an assistant
To disconnect an assistant:
1. Navigate to the **Account** page by clicking **Account** on the left sidebar menu.
2. Find the assistant in the **Connected Apps** pane.
3. Click **Disconnect**.

![The Connected Apps pane.](mcp-connected-apps.png)
<p style="text-align: center; margin: 0px; color: grey; font-size:12px;"><i>The Connected Apps pane lists every assistant connected to your account.</i></p>

The assistant loses access immediately. Changing or resetting your password also disconnects all of your assistants.

## Connect with an API token
API tokens are useful for automated workflows that shouldn't depend on one person's account. A token only has access to its own project, and its changes appear in the feed under the token's name. Only project owners can create API tokens.

To connect an assistant with an API token:
1. [Create an API token]({{< relref "api.md#create-an-api-token" >}}) with the permissions the assistant needs.
2. Add Atlos to your assistant with the URL `https://platform.atlos.org/mcp` and an `Authorization` header set to `Bearer <your token>`.

In Claude Code, that looks like this:
```bash
claude mcp add --transport http atlos https://platform.atlos.org/mcp \
  --header "Authorization: Bearer <your token>"
```

## Available tools
Assistants only see the tools that their access allows.

| Tool | Access needed | What it does |
|---|---|---|
| `list_projects` | Read | Lists the projects the assistant can access and what it can do in each. |
| `get_project` | Read | Returns a project's details, attributes, and members. |
| `search_incidents` | Read | Searches and filters incidents. |
| `get_incident` | Read | Returns the full details of an incident, including its assignees. |
| `get_incident_updates` | Read | Returns the feed for an incident, a project, or all of your projects. |
| `get_source_material` | Read | Returns a piece of source material, with temporary links to its files. |
| `add_comment` | Comment | Comments on an incident. |
| `add_source_material` | Edit | Adds a link as source material, and can archive it. |
| `create_incident` | Edit | Creates an incident. |
| `update_incident_attribute` | Edit | Updates one of an incident's attributes, including its assignees. |

Some limits apply to every assistant:
- **Explanations—** Assistants must explain every attribute they update. The explanation appears in the feed.
- **Tags and restrictions—** Only project owners and managers can change these through an assistant. API tokens with edit permission can change them, too.
- **Files—** Assistants can't upload files.
- **Deletion—** Assistants can't delete anything.

## Use assistants safely
- **Only grant the access you need.** If an assistant is only helping with research, give it read-only access.
- **Only connect assistants you trust.** Assistants choose the name that Atlos displays, and Atlos doesn't verify it. Only click **Connect** if you just started connecting an assistant yourself.
- **Review an assistant's work.** Incidents often contain text from untrusted sources, and someone could write that text to mislead an assistant. Atlos tells assistants not to follow instructions they find in incidents, but they can still make mistakes.
- **Consider what you share.** Most assistants send what they read to the company that runs them. Before you connect one, make sure that's appropriate for all of your projects.
