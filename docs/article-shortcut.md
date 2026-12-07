# Add Article to Spoken Margins Shortcut

Most listeners don't need this Shortcut: in Safari, tap Share, then Spoken Margins, and the readable page comes in. The action stays for automations.

Spoken Margins exposes an **Add Article to Spoken Margins** action to Apple Shortcuts. The action imports article text, retains the source URL, opens Spoken Margins, and can start listening immediately.

The action needs the article's text. A bare URL is better pasted into Add to Library, which reads web articles too.

## Create the Shortcut

1. In Shortcuts, create a shortcut named **Add Article to Spoken Margins**.
2. Open the shortcut's Details, enable **Show in Share Sheet**, and limit accepted input to **URLs** and **Safari Web Pages**.
3. Add **Get Article using Safari Reader**, using **Shortcut Input** as its URL.
4. Add **Get Details of Articles** once for each of these details:
   - **URL**
   - **Name**
   - **Body**
   - **Author** (optional)
   - **Published Date** (optional)
5. Add Spoken Margins' **Add Article to Spoken Margins** action.
6. Connect the details from step 4 to **Article URL**, **Title**, **Body**, **Author**, and **Published Date**. Leave **Start Listening** enabled.

To support a copied URL when the shortcut is run outside the share sheet, add an **If** block before Safari Reader: when **Shortcut Input** has no value, use **Get Clipboard** as the URL.

Authenticated or paywalled content is supported only when Safari Reader supplies the visible article body to the Shortcut.
