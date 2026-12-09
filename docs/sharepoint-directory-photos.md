# Case note: user photos stopped showing in a classic SharePoint people directory

**Setup:** a "company directory" page on a classic Enterprise Search Center site, using a people search results web part with display templates. Photos come from the user profile / Microsoft 365 profile.

**Symptom:** photos showed as broken images for everyone; users still had photos in Outlook/Teams. Image URLs pointed to `/_vti_bin/afdcache.ashx/...` and returned 403 (time-limited URL validation failed). Setting the profile picture flags manually failed with "This property is required by the system and cannot be blank".

## What to check
1. Open one broken image URL in a new tab and note the HTTP status and error.
2. Check the same user's photo in the modern **People** web part and in `https://<tenant>.sharepoint.com/_layouts/15/userphoto.aspx?size=M&accountname=<upn>`.
3. Check Microsoft 365 Service health / Message center for SharePoint issues.
4. Test as a different user and in a private browser window (cached tokens).

## Options
| Option | Effort | Notes |
|---|---|---|
| Wait / open a Microsoft support case | Low | Edge-cache or service-side issues can clear without changes; community reports matched this pattern |
| Point the display template's image at `userphoto.aspx` | Medium | Small change in the item display template (`Item_Person`) |
| Rebuild the directory as a modern page with the **People** web part or a search-based modern web part | Medium | Removes the dependency on classic display templates |

## Outcome in this case
Raised with Microsoft and documented the findings for the client (we didn't have admin rights to edit the site). The client was advised to plan the modern-page rebuild regardless, because classic search display templates are a legacy customisation.
