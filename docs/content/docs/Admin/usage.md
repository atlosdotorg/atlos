---
title: Usage
description: A guide to analyzing how people and projects use your instance of Atlos.
weight: 2
---

The usage page helps admins understand how their team uses Atlos: how much is happening, where, and who is doing it.

{{< callout type="warning" >}}
**This page explains admin-only features.**
If you don’t administer an instance of Atlos, these features are not relevant to your use of the platform.
{{< /callout >}}

![The usage page, showing uploads by project.](usage.png)
<p style="text-align: center; margin: 0px; color: grey; font-size:12px;"><i>Uploads by project over the last twelve weeks. The dashed line shows the twelve weeks before.</i></p>

To view the usage page:
1. Navigate to **Adminland**.
2. Click on the **Usage** tab.

## Explore usage
The boxes at the top show the totals for the dates you've chosen and how they compare with the same length of time before. Click on one to chart it.

To look at the data in another way, change the two menus above the chart. The first sets what is counted, and the second sets how it is split up. For example, you can show **comments** by **person**, or **active people** by **project role**.

To look closer at something, click on its color in the chart or its row in the table. The page narrows to what you clicked and splits it up further. For example, if uploads have fallen:
1. Click on **Uploads** to see uploads by project.
2. Click on the project with the largest fall to see who uploads to it.
3. Click on a person to see only their activity.

Click **Undo**, or use your browser's back button, to go back a step.

{{< callout type="info" >}}
The page's address changes with what you're viewing. Copy it to share a view with another admin, or bookmark it to come back to it later.
{{< /callout >}}

### Choose dates
Pick a time range at the top of the page, or click **Custom** to enter dates. Days begin and end at midnight UTC.

### Filter
Click **Filter** to narrow the page to certain projects, people, kinds of activity, project roles, or sources. If you select several projects, Atlos shows activity in any of them; if you select a project and a person, Atlos shows only that person's activity in that project. Filters apply to everything on the page.

### Sort
Click on a column heading to sort the table. The chart gives colors to the rows at the top of the table and combines the rest in gray, so sorting also changes which rows stand out. For example, sort people by **Change** to highlight those whose activity fell the most.

### Start from a common question
Click **Views** to choose from several ready-made views, such as **Who dropped off** and **Active people by project**.

## Learn more about a project or person
When you've narrowed the page to a single project or person, click the **About** link next to the filter.

- **A project's page** shows its activity, its incidents by status, and its members, beginning with those who have been inactive the longest.
- **A person's page** shows their activity in each of their projects, any API tokens they've created, and when they were last seen and last contributed. Someone who visits often but no longer contributes may need help, while someone who hasn't been seen in weeks may have moved on.

## What Atlos counts

| Atlos shows | Which means |
| --- | --- |
| **Contributions** | Every update to an incident: edits, uploads, comments, new incidents, and other changes, such as deleting an incident or moving it to another project |
| **Uploads** | Source material added to incidents |
| **Edits** | Changes to incidents' attributes |
| **Comments** | Comments on incidents |
| **New incidents** | Incidents created |
| **Active people** | People who made at least one contribution |
| **New sign-ups** | Accounts created |

Keep in mind:
- **Viewing isn't counted.** The usage page is based on changes to incidents, so someone who only reads doesn't appear as active.
- **People are counted once.** Someone active in two projects appears in both rows of the table, but adds one to the total. The rows can therefore add up to more than the total.
- **API activity isn't tied to a person.** Contributions made with [API tokens](/technical/api/) count toward projects but not as active people. Uncheck **Include API activity** to leave them out.
- **The Atlos bot isn't counted.** This includes its automated comments and incidents created through [bulk import](/investigations/import-and-export-data/).
- **Roles are current.** Activity is grouped by the role someone has in the project today. People who have left a project appear as **Not a member now**.

### Last seen
Atlos records when each person last used the platform while logged in, to within an hour. It keeps only the most recent time, not a history of visits, and shows it only to admins. Atlos began recording this when the usage page was added, so people who haven't visited since then appear as **Not yet recorded**.
