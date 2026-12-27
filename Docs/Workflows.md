# How Mendgrove handles work in progress

A view can disappear while a file is being read or a model is answering. Each operation has one owner. Canceling frees that owner to start the next request. A late result needs to match the current request and the profile or library it belongs to.

| Owner | States and transitions | Important boundary |
| --- | --- | --- |
| [Session](../Sources/Mendgrove/Session.swift) | Startup ends in ready or unavailable. Selection, commit, and library replacement are exclusive. | A second selection can supersede the first. A pending import enters review on the newly created profile. |
| [Calendar](../Sources/Mendgrove/CareCalendar.swift) | Personal or family, open or completed. Select a day or return to all dates. | Opening another person’s plan retains the shared view. The File menu, toolbar and calendar use the same date and ask who a shared plan is for. Switching profiles directly returns to that person’s calendar. |
| [Folder](../Sources/Mendgrove/FolderImport.swift) | Scan → choose → filter or validate → review. A refresh starts a new scan. | Only the current listing, selected offsets, and open panel can start review. |
| [Documents](../Sources/Mendgrove/ImportPanel.swift) and [CT](../Sources/Mendgrove/StudyImportPanel.swift) | Read → review → prepare or save. A failed study can be kept as separate files. | Validate the destination again after asynchronous work. Keep duplicate and alternate-series decisions with the study under review. |
| [Structured import](../Sources/Mendgrove/StructuredReview.swift) | Input → read → review or problem. During review, choosing, regrouping, filtering, and preparing are exclusive. | Duplicates, person confirmation, missing dates, and overlaps are separate decisions. |
| [Move between profiles](../Sources/Mendgrove/Transfer.swift) | Idle → preparing → ready or failed → moving. | Changing the grouping invalidates the old preview immediately. Each move checks the sheet, library revision, record, and destination before saving. |
| [Backup](../Sources/Mendgrove/Libraries.swift) | Choose → plan → ready → optional profile review → write → verified or failed. | A change of scope or source revision invalidates the plan. A partial export never becomes a finished file. |
| [Restore](../Sources/Mendgrove/RestoreFlow.swift) | Choose → inspect → password if required → verified preview → restore. | The preview owns its verified store. Choosing a different file discards the old store. |
| [Visit export](../Sources/Mendgrove/Visit.swift) | Idle → prepare → preview or write. Cancel returns to idle. | Each request captures the profile, page, revision, exact selection, and disclosure options. |
| [Assistant](../Sources/Mendgrove/AskController.swift) | Idle → search → answer. Reading an answer may require a server review first. | A server choice is bound to one answer. Cancel restores a pending question unless the person has typed a new one. |
| [Overview](../Sources/Mendgrove/OverviewAssistant.swift) | Hidden → ready → generating → ready or failed. | Saved facts remain readable. Results are reused only when the complete summary input matches. |
| [Model discovery](../Sources/Mendgrove/ModelDiscovery.swift) | Idle → checking → ready or unavailable. | Both pickers drop late results. Downloading a language asset and approving a request are separate actions. |
| [Updates](../Sources/Mendgrove/AppInfo.swift) | Idle → checking → compared or failed. Selecting a local app skips the network. | A comparison keeps the release and its source together. |

A single loading indicator can follow a task directly. Independent preferences such as a date range, a chart overlay, or whether to include notes stay independent. The [document viewer](../Sources/Mendgrove/DocumentViewerModel.swift) has a separate source state because showing a page and searching its text can happen together.

See the [app tests](../Tests/MendgroveAppTests) for rapid profile changes, stale exports, canceled answers, chart selection, and verified restore. The [core tests](../Tests/MendgroveCoreTests) cover data integrity and file formats.
