---
title: MCP
description: Connect AI agents to Atlos.
type: docs
sidebar:
  open: true
weight: 2
---

Atlos supports the [Model Context Protocol](https://modelcontextprotocol.io) (MCP), which lets investigators connect AI agents to their projects. A connected agent can search and read incidents. If you allow it, it can also comment on incidents, create them, and edit them.

There are two ways to connect an agent: with your Atlos account or with a project's API token.

{{< callout type="info" >}}
If you self-host Atlos, MCP is off by default. To turn it on, set the `MCP_ENABLED` environment variable to `true`. Replace `platform.atlos.org` with your own domain in the instructions below.
{{< /callout >}}

## Connect with your Atlos account
To connect an agent that supports signing in:
1. In your agent's settings, add Atlos as a custom connector or MCP server with the URL `https://platform.atlos.org/mcp`. Your agent will open Atlos in your browser.
2. Log in to Atlos, if you aren't already logged in.
3. Select what the agent can do: read; read and comment; or read, comment, and edit.
4. Click **Connect**.

![The page for connecting an agent to Atlos.](mcp-connect.png)
<p style="text-align: center; margin: 0px; color: grey; font-size:12px;"><i>Atlos shows what an agent will be able to do in each of your projects before you connect it.</i></p>

If you use a command-line agent, you can add Atlos with a command.

In Claude Code, run this command, then run `/mcp` inside Claude Code and select Atlos to sign in:
```bash
claude mcp add --transport http atlos https://platform.atlos.org/mcp
```

In OpenAI's Codex, run this command, then sign in when your browser opens:
```bash
codex mcp add atlos --url https://platform.atlos.org/mcp
```

### What an agent can access
An agent can work in all of your projects, including projects you join later. It can never do more than you can. The most it can do in a project depends on your role there:

| Your role | What an agent can do |
|---|---|
| Owner, Manager, or Editor | Read, comment, and edit |
| Viewer | Read and comment |
| Data-only viewer | Read incidents, but not the feed |

If your role changes, the agent's access changes with it. If you're removed from a project, the agent can no longer use that project.

Anyone in a project can connect an agent to it, and that agent can read whatever they can. If your investigation shouldn't be shared with AI agents, make sure your team knows not to connect them.

### How an agent's changes appear
An agent's comments and edits appear in the [feed](/incidents/comments-and-the-feed/) under your name, along with the name of the agent.

![Changes made by an agent in an incident's feed.](mcp-feed.png)
<p style="text-align: center; margin: 0px; color: grey; font-size:12px;"><i>Changes made through an agent are marked in the feed.</i></p>

### Disconnect an agent
To disconnect an agent that you connected with your Atlos account:
1. Navigate to the **Account** page by clicking **Account** on the left sidebar menu.
2. Find the agent in the **Connected Agents** pane.
3. Click **Disconnect**.

![The Connected Agents pane.](mcp-connected-agents.png)
<p style="text-align: center; margin: 0px; color: grey; font-size:12px;"><i>The Connected Agents pane lists every agent connected to your account.</i></p>

The agent can no longer use Atlos, starting immediately. Links to files that it already has can keep working for up to six hours, and it may keep anything it has already read.

Changing or resetting your password also disconnects all of the agents that you connected with your Atlos account.

## Connect with an API token
API tokens are useful for automated workflows that shouldn't depend on one person's account. A token only has access to its own project, and its changes appear in the feed under the token's name. Only project owners can create API tokens.

To connect an agent with an API token:
1. [Create an API token]({{< relref "api.md#create-an-api-token" >}}) with the permissions the agent needs.
2. Add Atlos to your agent with the URL `https://platform.atlos.org/mcp` and an `Authorization` header set to `Bearer <your token>`.

In Claude Code, that looks like this:
```bash
claude mcp add --transport http atlos https://platform.atlos.org/mcp \
  --header "Authorization: Bearer <your token>"
```

In OpenAI's Codex, save the token in an environment variable, then give Codex the variable's name:
```bash
export ATLOS_API_TOKEN="<your token>"
codex mcp add atlos --url https://platform.atlos.org/mcp \
  --bearer-token-env-var ATLOS_API_TOKEN
```

Agents connected this way don't appear in the **Connected Agents** pane, and changing your password doesn't disconnect them. To disconnect one, a project owner needs to deactivate its token on the project's **Access** page.

## Available tools
Agents only see the tools that their access allows.

| Tool | Access needed | What it does |
|---|---|---|
| `list_projects` | Read | Lists the projects the agent can access and what it can do in each. |
| `get_project` | Read | Returns a project's details, attributes, and members. |
| `search_incidents` | Read | Searches and filters incidents. |
| `get_incident` | Read | Returns the full details of an incident, including its assignees. |
| `get_incident_updates` | Read | Returns the feed for an incident, a project, or all of your projects. |
| `get_source_material` | Read | Returns a piece of source material, with temporary links to its files. |
| `add_comment` | Comment | Comments on an incident. |
| `add_source_material` | Edit | Adds a link as source material, and can archive it. |
| `create_incident` | Edit | Creates an incident. |
| `update_incident_attribute` | Edit | Updates one of an incident's attributes, including its assignees. |

Some limits apply to every agent:
- **Explanations—** Agents must explain every attribute they update. The explanation appears in the feed.
- **Tags and restrictions—** Only project owners and managers can change these through an agent. API tokens with edit permission can change them, too.
- **Files—** Agents can't upload files.
- **Deletion—** Agents can't delete anything.

## How we think about safety
Investigations on Atlos are often sensitive, and we don't take connecting AI agents to them lightly. Two principles guided how we built this feature:
- **You stay in control.** An agent can only access Atlos if someone connects it, and it can never do more than that person or API token can. You can disconnect it at any time, and a project owner can deactivate an API token at any time.
- **Mistakes should be easy to spot and hard to make permanent.** Changes made through an agent are marked in the feed, every attribute it updates comes with an explanation, and it can't delete incidents, comments, or source material.

These protections reduce the risks of using AI in an investigation, but they don't eliminate them. You can learn more about our approach to security in our [risk model](/safety-and-security/risk-model/).

## Use agents safely
- **Only grant the access you need.** If an agent is only helping with research, give it read-only access.
- **Only connect agents you trust.** Agents choose the name that Atlos displays, and Atlos doesn't verify it. Only click **Connect** if you just started connecting an agent yourself.
- **Review an agent's work.** Incidents often contain text from untrusted sources, and someone could write that text to mislead an agent. Atlos tells agents not to follow instructions they find in incidents, but they can still make mistakes.
- **Consider what you share.** Most agents send what they read to the company that runs them. Before you connect one, make sure that's appropriate for all of your projects.
- **Check whether your project [syncs with the Internet Archive](/incidents/source-material/#enable-internet-archive-archival).** If it does, any link that an agent adds is submitted to the Internet Archive, even if the agent doesn't archive it in Atlos. Pages in the Internet Archive are public.
