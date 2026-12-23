# Chameleon

A mobile-first word game for 3–20 friends. Join on your own phone, privately flip a card, then give clues and vote out loud or on a call. The host chooses one category, the number of Chameleons and whether they can see one another’s names.

## Try it before setup

On Windows, right-click the ZIP and choose **Extract All**. Open the extracted **index.html** in a browser. Choose **Create room**, enter a nickname and select **Start preview**. Pick a category, choose **Done**, then **Start round**. Tap the card to reveal or hide it.

The local preview includes five sample players. You get a word on the first round and the Chameleon role on the second. To see teammates, set at least two Chameleons and turn on **Show teammates**. Preview codes cannot be shared. Real multiplayer starts when you fill in both values in config.js.

## 1. Create a Supabase project

1. Sign in to the [Supabase dashboard](https://supabase.com/dashboard). Select **New project**, choose an organization, enter a project name, generate and save a database password, choose a nearby region and create the project. Use a separate project for this game. Leave the Data API enabled.
2. Open [Authentication settings](https://supabase.com/dashboard/project/_/auth/providers) for that project. Find **Allow anonymous sign-ins** under **Sign In / Providers** or the general authentication settings. Enable it and save. Leave new sign-ups enabled. Players will use nicknames without entering email addresses.
3. Open the extracted **supabase/setup.sql** in VS Code or Notepad. Press **Ctrl+A**, then **Ctrl+C**. In the project's [SQL Editor](https://supabase.com/dashboard/project/_/sql/new), start a new query, paste the entire script, and choose **Run**. Run as the default project administrator. The script creates the tables, permissions, server-side game function, Realtime publication entry and 1,050 words. It refreshes its own notification policy when rerun.
4. After it succeeds, run this separate check in a new query.

```sql
select count(distinct category) as categories, count(*) as words
from chameleon_private.words;

select schemaname, tablename from pg_publication_tables
where pubname = 'supabase_realtime' and tablename = 'chameleon_updates';
```

Expect **21** categories and **1,050** words in the first result and **public / chameleon_updates** in the second. Some editors show only the last result. Run the statements separately if needed. The game tables are under the private schema. Leave that schema out of the exposed Data API schemas.

## 2. Connect the website

In the dashboard, choose **Connect** and copy the **Project URL** and **Publishable key**. The key starts with `sb_publishable_`. You can also find the key under **Settings → API Keys**.

Edit the extracted **config.js** as plain text. Keep the quotation marks and replace the two empty strings with your values.

```js
window.CHAMELEON_CONFIG = {
  url: "https://YOUR_PROJECT_REF.supabase.co",
  publishableKey: "sb_publishable_YOUR_KEY"
};
```

Use the base project URL without a path such as /rest/v1. Save as **config.js**, keeping the .js extension. This file is public. **Never put a database password, secret key, service_role key or personal token here or in the repository.** The publishable key is designed for the browser. Supabase Auth identifies each guest, and the database checks room membership and host privileges.

No Node.js installation, build command, Supabase CLI, redirect URL, Edge Function deployment or additional server is needed. This package uses a PostgreSQL function for game actions. No configuration is required in the other files.

## 3. Publish on GitHub Pages

1. At [github.com/new](https://github.com/new), create an empty **public** repository named **chameleon**. Leave the options to create a README, license and .gitignore unchecked. The ZIP already includes a README.
2. On the empty repository page, choose **uploading an existing file**. For an existing repository use **Add file → Upload files**. In the extracted directory, select all the files and folders alongside index.html and drag them onto the upload page. Include both **assets** and **supabase**. Commit to **main**.
3. Verify that **index.html**, **config.js** and **assets/** are visible on the repository’s first page. Upload the extracted contents directly. A ZIP or a nested chameleon folder will not put the home page at the right location.
4. Go to **Settings → Pages → Build and deployment**. Under **Source**, choose **Deploy from a branch**. Choose **main** and **/(root)**. Save.
5. Wait for the Pages deployment to finish in **Actions**. In **Settings → Pages**, open **Visit site**. A repository called chameleon usually publishes at `https://YOUR-USERNAME.github.io/chameleon/`. The site uses relative paths so you can also pick another repository name.
6. Share the published site link with friends. The host creates a room, taps the five-character code to copy it and shares it privately. Each friend opens the same site and chooses **Join room**.

If you prefer Git, open PowerShell in the extracted folder and use the commands below instead of the browser upload. Replace YOUR-USERNAME before running them against the empty repo. Then follow steps 4–6 above.

```powershell
git init -b main
git add .
git commit -m "Add Chameleon game"
git remote add origin https://github.com/YOUR-USERNAME/chameleon.git
git push -u origin main
```

## 4. Test the published game

- Use three phones or three independent browser profiles. For example, open Chrome, an Incognito window and Edge. Ordinary tabs in one profile share an identity. Multiple Incognito windows can also share an identity.
- Create and join one room. Confirm the roster updates on each device. At three connected players the host can choose **Set up round**. **Start round** stays disabled until a category is selected.
- Select Food and one Chameleon. Confirm two devices see the same word and one sees only the role and category. Refresh one device to verify that its card stays the same and is face down.
- Join from a fourth device during play. This device should wait until the next deal. End the round, check the reveal on every device and choose **Next round**. With four players you can choose two Chameleons and enable **Show teammates**.
- Test host transfer by closing every game tab on the host device. Keep at least one other player’s game open. After about 60 seconds, that player or another eligible player should gain host controls. The original cards stay in place.

## How rooms behave

- The 20 seats include the host and anyone waiting. A round needs at least three connected players and at least two players who know the word. The game draws at random without repeating a word until that room uses up its category. Roles are randomized independently each round.
- The menu in the top right shows the roster. In the lobby, the host can remove a player using the × beside the name. A removed session cannot rejoin that room. A nickname is unique within a room, ignoring case.
- A card hides when you switch tabs. To reconnect, use the same device and browser profile without clearing site data. Choosing **Leave room** gives up the seat. A host who explicitly leaves transfers control immediately.
- Realtime sends change notices. Each device also checks in about every five seconds, so the game can recover if a notice is missed. The database measures 60 seconds since the host’s last check-in and transfers on the next room request. It favors the earliest joined connected player in the current round, then waiting players. A host who returns after the transfer rejoins as a player. When every screen is asleep, no request runs until someone returns. Keep the host’s page open during long discussions.
- Rooms expire after about six hours without activity. The next room creation clears expired rooms and their game data. Supabase anonymous Auth users are independent of room cleanup. See the anonymous user guide below before operating a widely shared service.
- This is designed for friends. Anyone with the link can create a room, and a code is a casual invite. Share codes privately. Supabase project admins can inspect game data. The player interface and its database function keep cards private from other players, including the host.

## Troubleshooting

| Symptom | What to check |
| --- | --- |
| The site shows Local preview | Both settings in config.js are blank. Commit the configured file and hard-refresh with Ctrl+F5 after Pages finishes. |
| GitHub Pages shows 404 | Check the selected branch, root folder, repository name, latest Actions run and lowercase index.html. |
| Anonymous sign-ins are disabled | Enable anonymous sign-ins and new sign-ups in the same Supabase project as the URL. |
| Invalid API key or failed to fetch | Verify the URL and matching publishable key. Check that the project is running and the browser has internet access. |
| Missing function or schema cache | Run the full setup.sql in the same project. Confirm the public schema is available to the Data API. Reload after a short wait. |
| Roster takes several seconds | The fallback check-in is working. Verify the publication query in step 1 and check whether the network blocks WebSockets. |
| You get the same person in two tabs | Use a separate device or independent browser profile for each player. |
| Too many sign-ins | Reuse existing profiles. Supabase limits anonymous registrations per IP, which matters on shared Wi-Fi. Check Authentication rate limits and usage. |

## Files and maintenance

- **index.html**, **styles.css** and **app.js** contain the interface, animations, browser state and multiplayer calls.
- **config.js** is the only required edit. **preview.js** and **samples.js** power the unconfigured walkthrough.
- **supabase/setup.sql** contains all database logic and word packs. To extend a pack, add words separated by vertical bars to its seed row and run the script again. Existing words remain. The first load creates 21 packs with 50 entries each.
- **assets/** includes the local SVG art, DM Sans and Poppins fonts with their licenses, and the bundled Supabase JavaScript client v2.120.1 with third-party notices.
- Monitor Supabase usage if you share this publicly. Anonymous registrations consume resources. Before enabling CAPTCHA, add the matching challenge and token handling to the client. The shipped app uses the ordinary anonymous sign-in flow.

### Official references

[Supabase anonymous sign-ins](https://supabase.com/docs/guides/auth/auth-anonymous) · [API keys](https://supabase.com/docs/guides/getting-started/api-keys) · [Realtime](https://supabase.com/docs/guides/realtime/postgres-changes) · [GitHub Pages publishing source](https://docs.github.com/en/pages/getting-started-with-github-pages/configuring-a-publishing-source-for-your-github-pages-site)
