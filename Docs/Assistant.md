# Ask Mendgrove

Choose a person, press **⌘J**, then ask a question in English. Press Return or choose **Ask**. Check the name and selection under the question. Use the source beside an answer to open the saved entry or page.

![Questions suggested for an invented profile](Screenshots/Assistant.png)

## Health summary on Overview

Switch profiles in the sidebar to see each person’s own highlights. The summary covers up to three things, such as the latest report, two dated readings or the next appointment. It can leave out other records. Look at the dates, especially if a profile has mostly old records.

![Three highlights and their sources from a fictional profile](Screenshots/Summary.png)

- **Saved records** appears as soon as the facts are ready. This view also works with AI turned off or unavailable. An empty profile invites you to add a record.
- **Apple Intelligence** means the on-device model helped select highlights. It can choose an exact sentence from a short visit, symptom entry or note. Mendgrove supplies the numbers, dates, units, range comparisons, appointments and source links. It excludes AI drafts and never asks the model to interpret images.
- **Each highlight** opens a report, measurement history or saved entry. Choose **Sources** to see the evidence directly below each line. A report can contain results without numeric ranges. The source row shows how many were left out of the comparison.
- **The menu beside the summary** lets you stop or refresh the summary, turn off **Automatic AI Summaries** for this Mac, copy the summary, or ask a follow-up in Ask Mendgrove. When automatic summaries are off you can request a single summary from the same menu.

The model runs only when you open Overview for a person with enough information, or request a refresh. It receives up to eight short descriptions for that profile, including at most one short note. Overview always uses the on-device Apple model, even if you chose a different model for questions. Automatic summaries start on unless you previously chose to use saved matches alone. You can change that under **Ask Mendgrove → Options**. Only the app’s current session keeps the result. A record change clears it. Nothing is filed in your timeline or backup.

## Try a question

| Question | How to read the answer |
| --- | --- |
| What changed between my last two lab reports? | Look at the dates, labs, units and flags. **Full comparison** includes tests that appear on just one report. |
| What was my last LDL? | Open the saved result. Try “And the one before?” to go back a reading. |
| What does eGFR mean? | Read a brief definition from the built-in glossary. The reading link opens a reference in your browser. |
| What was my average sleep in the past 7 days? | Check the device and how many days have data. The average excludes missing days. |
| What did the discharge instructions say about follow-up? | Open the passage to confirm the exact wording and dates. Check the calendar separately to see what you have scheduled. |
| Which medications are marked active? | The list reflects the status you saved. Check the dates on old entries. |
| What changed since my last visit? | Check which visit was used. Open **Visit prep** to select records and prepare questions. |

**To understand a report**, use **Summary** on the report. **To ask about one page**, open the document and use its menu. The selection stays visible under the question. Change it there or use **New** to return to the whole profile. A selected page can include saved readings linked to that page. A file can contain several collections.

**To find something quickly**, try **⌘K** for words or a title. A missing result can mean a different spelling, unreadable page, missing date or wrong profile. Read the saved document, check its searchable text and correct any transcription errors. A photo of a number can be searchable without having a linked measurement. Save and check the value before using it for calculations.

![An average calculated from six nights in a fictional seven-day period](Screenshots/Answer.png)

## How much should I trust an answer?

- **Saved values and calculations** come from the selected records. The app keeps sources, units and lab methods separate. It leaves missing observations blank and shows when data covers only part of a period. Check the time span and the original before comparing values.
- **Matching passages** show text from the records. A passage can be about a relative, a past condition or something the report rules out. Check the surrounding lines.
- **AI summaries** use a short selection of those passages. Each accepted point has a supporting quote. Some answers show only the quotation. A model can leave out a key condition or misunderstand a sentence even when its quote is accurate. A search can miss a page. Read the original for medications, timing and follow-up instructions.
- **Definitions** describe common tests and measurements. They cannot tell you what an individual result means for your health. Use a clinician for diagnosis, medical advice and treatment decisions.

The history button keeps up to 12 recent questions in the current conversation. Each person has a separate session. Use **Clear Conversation** to discard a thread. Changing the records clears stale answers. Closing the library or quitting clears the session. Questions do not change your records, make appointments or create reminders.

## Optional local AI

Open **Ask Mendgrove → Options**. You can set automatic summaries and AI for document questions separately. Calculations, definitions, record lookups and passages work with both switches off.

| Option | Setup and behavior |
| --- | --- |
| Apple Intelligence | On supported systems with macOS 26 or later, the app uses the on-device model for eligible text questions. If it is unavailable, use **Check again** or the [Apple setup guide](https://support.apple.com/en-us/121115). Allow time for macOS to finish preparing the model. |
| English text matching | A separate optional Apple model can reorder closely matched passages. Word search works immediately. When the model is missing, choose **Download…** and confirm to ask macOS for the assets. A status check never starts that download. The app does not include records in the request. The same setting is available under **Library & backups → On this Mac**. |
| Ollama or LM Studio | Start a local server with a downloaded chat model that supports [Ollama structured outputs](https://docs.ollama.com/capabilities/structured-outputs) or [LM Studio structured output](https://lmstudio.ai/docs/developer/openai-compat/structured-output). Choose **Find models**, select one and review the excerpts before each request. Leaving Ask Mendgrove clears that server selection. |

Server requests go to 127.0.0.1 on port 11434 or 1234. The app rejects redirects. The server can still keep or forward what it receives. Check its settings and use a trusted local model. [Ollama’s FAQ](https://docs.ollama.com/faq) explains how to turn off its cloud features. Mendgrove has no hosted chat integration.

## Writing something to keep

Choose **Write**. Select up to 12 records, check the exact excerpts and choose a summary, dates or questions for your next visit. Opening Write from a page-specific question keeps that page selected. A blank or missing page requires a new selection. Approval for a local server covers one generation with the reviewed text, question, sources, and model. Check each statement against the listed originals. The draft can have incorrect or missing source numbers. Edit it before saving a copy. Saved drafts are labeled **AI draft** and excluded from automatic passage searches. A draft note is part of the library and its backups.

## Design and evidence

[MyChart’s Emmie](https://www.epic.com/software/emmie/), [Guava](https://guavahealth.com/faq) and [ChatGPT Health](https://openai.com/index/health-in-chatgpt/) illustrate useful tasks such as finding visit instructions, bringing multiple sources together and preparing questions. Mendgrove works from one person’s imported library. It has no connection to those products.

The [2026 ArchEHR-QA shared task](https://aclanthology.org/2026.cl4health-1.23/) evaluates finding evidence and generating answers separately. Work on [verifiable chart summaries](https://pubmed.ncbi.nlm.nih.gov/40502573/), [checking medical AI citations](https://pubmed.ncbi.nlm.nih.gov/40240349/) and [negation, history and subject in clinical text](https://pubmed.ncbi.nlm.nih.gov/19435614/) informed the following design choices.

1. Resolve the selected profile, dates and source selection first. Answer supported structured questions directly. Recheck the person, selection and library revision before displaying a result.
2. Search for relevant passages using the wording, synonyms and the structure of each page. Optional English matching can refine the ranking. Word matching is the default. In a small fictional comparison on one Mac, the extra model took longer to start and did not reliably improve retrieval. The check used invented text and measured retrieval only.
3. For narrative questions, allow at most eight short excerpts of up to 540 characters and a question of up to 600 characters. The number may be smaller to fit [Apple’s context window](https://developer.apple.com/documentation/technotes/tn3193-managing-the-on-device-foundation-model-s-context-window). A model can propose up to four points with numbered passages. The app resolves its own links, checks quoted text against the passage and filters changes to details such as numbers, timing and negation. Unusable responses leave the passages available.
4. Keep model availability separate from record access. Apple exposes [availability](https://developer.apple.com/documentation/naturallanguage/nlcontextualembedding/hasavailableassets) and [explicit asset requests](https://developer.apple.com/documentation/naturallanguage/nlcontextualembedding/requestassets%28completionhandler%3A%29) separately. [Apple’s design guidance](https://developer.apple.com/design/human-interface-guidelines/generative-ai) and [safety recommendations](https://developer.apple.com/documentation/foundationmodels/improving-the-safety-of-generative-model-output) informed the labels, source checks and fallback behavior.

Apple’s [newer Foundation Models capabilities](https://developer.apple.com/videos/play/wwdc2026/241/), [Private Cloud Compute](https://developer.apple.com/videos/play/wwdc2026/319/) and [hosted retrieval](https://developers.openai.com/api/docs/guides/retrieval/) offer other ways to work with longer material. A network service would require separate choices about authorization, cost, retention and [data controls](https://developers.openai.com/api/docs/guides/your-data/). This version keeps retrieval local and works without an account or continuous connection.

[Testing and limits](Testing.md) · [Reading lab results](LabResults.md) · [Design and Apple silicon](Design.md)
