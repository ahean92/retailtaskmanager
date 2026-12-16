// Доска Service Desk (board/TaskBoardView.lsf): собственная копия kanban.js, чтобы доработки
// новой доски не трогали доску списка задач. Отличия от kanban.js: все глобальные имена с
// префиксом sdKanban (оба файла грузятся в одну страницу); canDrop получает третьим
// аргументом колонку; «+» в колонке — только при config.createStatus; цвет колонки (color) —
// полосой над заголовком. Стили и dragula — общие, их грузит StoreTaskKanban (kanban.css,
// dragula.js/css). Фиксы в kanban.js сюда переносить руками, сравнив.
//
// Kanban board rendering for the task board (a CUSTOM object component of the tasks form).
// storetaskboard.js calls sdKanban(config) with accessors over the form's properties; everything
// else — the board/column scaffold, the cards, initials avatars, localized dates, drag-and-drop
// and the click preview popup (the Edit/Delete affordance; double-click also edits) — lives here.
// Adapted from the kanban component of lsfusion-solutions/mycompany (Apache 2.0).
//
// The scaffold is built once and survives updates: columns are rebuilt only when the status list
// itself changes. Cards are added, refilled, moved and removed through controller.diff(), so an
// update touches the cards that actually changed. Column nodes, and with them their scroll
// position, live as long as the scaffold; the single dragula instance lives as long as the component.

// deterministic hue from a string — same hashing the shift schedule / activity calendar use for
// avatars, so a person keeps the same colour across the app
function sdKanbanHueOf(str) {
    let h = 0;
    str = str || "?";
    for (let i = 0; i < str.length; i++) h = (h * 31 + str.charCodeAt(i)) % 360;
    return h;
}

function sdKanbanInitialsOf(str) {
    let parts = (str || "").trim().split(/\s+/).filter(Boolean);
    if (!parts.length) return "?";
    let s = parts[0][0] + (parts.length > 1 ? parts[parts.length - 1][0] : "");
    return s.toUpperCase();
}

function sdKanbanAvatar(el, name) {
    el.style.setProperty("--ahue", sdKanbanHueOf(name));
    el.textContent = sdKanbanInitialsOf(name);
}

// localized short weekday (Mon-first) and full month names in the browser locale, mirroring the
// activity calendar so kanban dates read the same as in Activities
let sdKanbanDateNamesCache;
function sdKanbanDateNames() {
    if (sdKanbanDateNamesCache !== undefined) return sdKanbanDateNamesCache;
    try {
        const cap = (s) => s ? s.charAt(0).toUpperCase() + s.slice(1) : s;
        const wd = [], mo = [];
        const fw = new Intl.DateTimeFormat(undefined, { weekday: "short" });
        for (let i = 0; i < 7; i++) wd.push(cap(fw.format(new Date(2024, 0, 1 + i)))); // 2024-01-01 is a Monday
        const fm = new Intl.DateTimeFormat(undefined, { month: "long" });
        for (let i = 0; i < 12; i++) mo.push(cap(fm.format(new Date(2024, i, 1))));
        sdKanbanDateNamesCache = { wd, mo };
    } catch (e) {
        sdKanbanDateNamesCache = null;
    }
    return sdKanbanDateNamesCache;
}

// "Чт, 18 Июнь 2026" — full localized date in the browser locale, like the activity calendar's date row
function sdKanbanFormatDate(dateVal) {
    const m = moment(dateVal);
    const names = sdKanbanDateNames();
    return names
        ? names.wd[(m.day() + 6) % 7] + ", " + m.date() + " " + names.mo[m.month()] + " " + m.year()
        : m.format("YYYY-MM-DD");
}

// "type : name" header text, omitting either side / the separator when absent
function sdKanbanHeader(type, name) {
    return (type ? type : "") + (name && type ? " : " : "") + (name ? name : "");
}

// Map an lsFusion Color id (see utils/Color.lsf) to a badge's colour classes. Base ids (warning,
// danger, secondary, …) use Bootstrap's solid .text-bg-*, which the web client bundles. The "*Subtle"
// ids (warningSubtle, dangerSubtle, …) have NO Bootstrap equivalent in the bundle — there is no
// .text-bg-*-subtle utility, and lsFusion ships neither .text-*-emphasis nor .border-*-subtle — so
// "text-bg-warningSubtle" matched nothing and the badge rendered with no colour. Subtle ids instead
// get the board's own .kanban-tag-subtle-* classes (defined in kanban.css), which paint from the
// --bs-*-bg-subtle vars (themed in dark mode where lsFusion defines them) with a fixed RGB fallback.
function sdKanbanBadgeClasses(id, fallback) {
    id = id || fallback;
    const subtle = /^(.+)Subtle$/.exec(id);
    if (subtle) return "kanban-tag-subtle kanban-tag-subtle-" + subtle[1];
    return "text-bg-" + id;
}

// The base Bootstrap colour name behind a Color id, dropping the "Subtle" suffix (warningSubtle ->
// warning). Used for the thin card left-accent and the popup top border, where a full-strength hue
// reads better than the near-invisible subtle tone (the soft fill is reserved for the badges).
function sdKanbanBaseColor(id) {
    return id ? id.replace(/Subtle$/, "") : id;
}

// a calendar-icon + localized-date row; `overdue` paints it red (used for a passed due date)
function sdKanbanDateRow(cls, dateVal, overdue) {
    let row = document.createElement("div");
    row.className = cls;
    if (overdue) row.classList.add("overdue");
    let icon = document.createElement("i");
    icon.className = "bi bi-calendar-event";
    row.appendChild(icon);
    let text = document.createElement("span");
    text.textContent = sdKanbanFormatDate(dateVal);
    row.appendChild(text);
    return row;
}

// after a drag, collect the new order of the cards in a column into a changeProperties batch.
// Orders are 1-based: the web client turns a JS 0 into NULL on its way to the server, so a card
// dropped at the top of a column would lose its order entirely if we sent 0.
function sdKanbanCollectReorder(batch, elements, key, canReorder) {
    for (let i = 0; i < elements.length; i++)
        if (elements[i][key] && (!canReorder || canReorder(elements[i][key]))
                && elements[i][key].currentOrder !== i + 1) {
            batch.properties.push("currentOrder");
            batch.objects.push(elements[i][key]);
            batch.values.push(i + 1);
        }
}

// Allowlist sanitizer for stored rich-text chat messages (RICHTEXT/HTML), shown in the card popup.
// Renders the Quill formatting while dropping scripts, event handlers, inline styles and unsafe URLs
// so stored markup can't execute. Parsing happens in a detached <template> whose content is inert (no
// scripts run, no images load); we rebuild from scratch keeping only allowed tags. Same sanitizer as
// the comments / activities components.
function sdKanbanSanitizeHtml(html) {
    const ALLOWED = { A: 1, B: 1, STRONG: 1, I: 1, EM: 1, U: 1, S: 1, P: 1, BR: 1, OL: 1, UL: 1, LI: 1, SPAN: 1, BLOCKQUOTE: 1, PRE: 1, CODE: 1, H1: 1, H2: 1, H3: 1, H4: 1 };
    const SAFE_HREF = /^(https?:|mailto:|tel:|#|\/)/i;
    const tpl = document.createElement("template");
    tpl.innerHTML = String(html == null ? "" : html);
    const clean = (src, dst) => {
        for (const node of Array.from(src.childNodes)) {
            if (node.nodeType === 3) {
                dst.appendChild(document.createTextNode(node.nodeValue));
            } else if (node.nodeType === 1 && ALLOWED[node.tagName]) {
                const el = document.createElement(node.tagName);
                if (node.getAttribute("class")) el.setAttribute("class", node.getAttribute("class"));
                if (node.tagName === "A") {
                    const href = (node.getAttribute("href") || "").trim();
                    if (SAFE_HREF.test(href)) {
                        el.setAttribute("href", href);
                        el.setAttribute("target", "_blank");
                        el.setAttribute("rel", "noopener noreferrer");
                    }
                }
                clean(node, el);
                dst.appendChild(el);
            } else if (node.nodeType === 1) {
                clean(node, dst); // disallowed tag: keep its sanitized children, drop the wrapper
            }
        }
    };
    const out = document.createElement("div");
    clean(tpl.content, out);
    return out.innerHTML;
}

// config = {
//   key,            // "task" — the field stored on the card element, used by drop/reorder/refill
//   createStatus,   // action alias to create a new item in a status column
//   canCreateStatus // optional 0/1 option: hide "+" when creation is unavailable
//   header(item)   -> string,             // card header (type : object); falsy = no header
//   subtitle(item) -> string,             // muted title line (author)
//   id(item)       -> number|null,        // id of the item itself; the highlight compares it with parentKey
//   parentKey(item) -> number|null,       // id of the parent task; hovering a card highlights its
//                                         //   subtasks (same parentKey) and, for a subtask, its parent
//   text(item)     -> string,             // main line (name); falsy/absent = no line
//   created(item)  -> date|null,          // creation date at the top, never highlighted
//   assignee(item) -> string,             // assignee name (initials avatar + name); falsy = no block
//   assigneeChoices(item) -> [{id, name, team}], // preloaded popup choices
//   assigneeChoicesUrl(item) -> string,           // load popup choices on demand
//   prepareDrop(item) -> void,                    // optionally load transition rules on drag
//   due(item)      -> date|null,          // due date footer, red once it has passed
//   badge(item)    -> string|null,        // small pill under the subtitle (e.g. «Создана мной»); absent = none
//   muted(item)    -> boolean,            // card drawn dimmed (sd-card-muted); absent = never
//   watcherOnly(item) -> boolean,         // show the read-only watcher marker; absent = never
//   status(item)   -> string,             // popup only: status-name pill
//   priority(item) -> string,             // popup only: priority name (coloured via item.idColorPriority)
//   pinnedMessagesUrl(item) -> string,    // load pinned chat messages on demand
//   canAssign(item) -> boolean,           // may the card's assignee be changed in the popup
//   canReorder(item) -> boolean,          // may a drop update this card's personal order
//   canDrop(item, statusId, status) -> boolean, // may the card move to that column (a workflow rule
//                                         //   on the server); status is the column object from
//                                         //   options.statuses; absent = any open column accepts it
//   createStatus    // optional: without it columns get no "+" button
//   canClose(item) -> boolean,            // may the card be dropped into a closed column, i.e. be
//                                         //   closed from the board; absent = closed columns are
//                                         //   read-only for every card
// }
function sdKanban(config) {
    const key = config.key;

    // ---- click popup ("красивая форма-подсказка", mirroring the activity calendar's .acal-pop) ----
    // One popup element is reused for every card. Clicking a card opens its preview and quick actions;
    // it stays open until the user clicks outside it, scrolls the board, drags a card, or runs an action.
    function hidePopup(st) {
        st.popupGeneration++;
        st.pop.style.display = "none";
        if (st.popCard) st.pop.textContent = "";
        st.popCard = null;
        st.popupPins = null;
    }

    // URL включает задачу и редакцию закреплений. Повторная отрисовка того же окна
    // использует уже начатый запрос или его результат до закрытия окна.
    function popupPins(st, anchor, url) {
        if (st.popCard === anchor && st.popupPins && st.popupPins.url === url)
            return st.popupPins;

        const pins = { url: url, index: 0 };
        pins.request = fetch(url, { credentials: "same-origin", cache: "no-store" })
            .then(function (response) {
                return response.json().then(function (data) {
                    if (!response.ok)
                        throw new Error(data && data.message || "Не удалось загрузить закреплённые сообщения");
                    if (!Array.isArray(data))
                        throw new Error("Сервер вернул некорректный список закреплённых сообщений");
                    return data;
                });
            });
        st.popupPins = pins;
        return pins;
    }

    function positionPopup(pop, anchor) {
        const ar = anchor.getBoundingClientRect();
        const pw = pop.offsetWidth, ph = pop.offsetHeight;
        const vw = window.innerWidth, vh = window.innerHeight;
        let left = ar.right + 8;
        if (left + pw > vw - 6) left = ar.left - pw - 8;
        if (left < 6) left = Math.max(6, (vw - pw) / 2);
        let top = ar.top - 2;
        if (top + ph > vh - 6) top = Math.max(6, vh - ph - 6);
        if (top < 6) top = 6;
        pop.style.left = Math.round(left) + "px";
        pop.style.top = Math.round(top) + "px";
    }

    // Bootstrap theme colour for a priority, matching the card's left-accent mapping in kanban.css,
    // used here for the popup's top border so it reads as the same card.
    const PRIO_VAR = { danger: "--bs-danger", warning: "--bs-warning", success: "--bs-success",
                       info: "--bs-info", primary: "--bs-primary", secondary: "--bs-secondary" };

    function popButton(cls, icon, label, title, onClick) {
        let b = document.createElement("button");
        b.type = "button";
        b.className = "kanban-pop-btn " + cls;
        if (title) b.title = title;
        let i = document.createElement("i");
        i.className = icon;
        b.appendChild(i);
        if (label) { let s = document.createElement("span"); s.textContent = label; b.appendChild(s); }
        b.addEventListener("click", onClick);
        return b;
    }

    function showPopup(st, item, anchor) {
        const popupGeneration = ++st.popupGeneration;
        const i18n = st.i18n || {};
        const pop = st.pop;
        pop.className = "kanban-pop";
        const prioColor = sdKanbanBaseColor(item.idColorPriority);
        pop.style.borderTopColor = (prioColor && PRIO_VAR[prioColor])
            ? "var(" + PRIO_VAR[prioColor] + ")" : "var(--bs-primary, #2563eb)";
        pop.innerHTML = "";

        // «В архив» (у архивной карточки — «Вернуть из архива») — в правом верхнем углу окна, если
        // конфигурация знает действие (config.archive / config.unarchive) и карточке можно
        // (config.canArchive)
        const inArchive = !!(config.archived && config.archived(item));
        const archiveAction = inArchive ? config.unarchive : config.archive;
        if (archiveAction && (!config.canArchive || config.canArchive(item))) {
            let archiveLabel = inArchive ? (i18n.unarchive || "Вернуть из архива") : (i18n.archive || "В архив");
            let ab = popButton("sd-pop-archive", inArchive ? "bi bi-box-arrow-up" : "bi bi-archive",
                    archiveLabel, archiveLabel, function () {
                let popped = st.popCard;
                hidePopup(st);
                if (popped) st.controller.changeProperty(archiveAction, popped[key]);
            });
            pop.appendChild(ab);
            pop.classList.add("sd-pop-has-archive");
        }

        // header (type : object) as a quiet uppercase label
        let header = config.header(item);
        if (header) {
            let h = document.createElement("div");
            h.className = "kanban-pop-type";
            h.textContent = header;
            pop.appendChild(h);
        }

        // status + priority badges (status is a neutral pill; priority is tinted with its colour)
        let statusName = config.status ? config.status(item) : null;
        let priorityName = config.priority ? config.priority(item) : null;
        if (statusName || priorityName) {
            let badges = document.createElement("div");
            badges.className = "kanban-pop-badges";
            if (statusName) {
                let b = document.createElement("span");
                b.className = "kanban-pop-status";
                b.textContent = statusName;
                badges.appendChild(b);
            }
            if (priorityName) {
                let b = document.createElement("span");
                b.className = "kanban-pop-prio badge rounded-pill " + sdKanbanBadgeClasses(item.idColorPriority, "secondary");
                b.textContent = priorityName;
                badges.appendChild(b);
            }
            pop.appendChild(badges);
        }

        // subtitle (author)
        let subtitle = config.subtitle(item);
        if (subtitle) {
            let s = document.createElement("div");
            s.className = "kanban-pop-subtitle";
            s.textContent = subtitle;
            pop.appendChild(s);
        }

        // main text (task name)
        let text = config.text ? config.text(item) : null;
        if (text != null && text !== "") {
            let t = document.createElement("div");
            t.className = "kanban-pop-title";
            t.textContent = text;
            pop.appendChild(t);
        }

        // created / due dates (due turns red once it has passed)
        let meta = document.createElement("div");
        meta.className = "kanban-pop-meta";
        let created = config.created(item);
        if (created)
            meta.appendChild(sdKanbanDateRow("kanban-pop-row", created, false));
        let due = config.due(item);
        if (due) {
            let overdue = moment(due).isBefore(moment(), "day");
            meta.appendChild(sdKanbanDateRow("kanban-pop-row", due, overdue));
        }
        if (meta.childElementCount) pop.appendChild(meta);

        let assignee = config.assignee ? config.assignee(item) : null;
        const canAssign = !config.canAssign || config.canAssign(item);
        const assigneeChoices = config.assigneeChoices ? config.assigneeChoices(item) : [];
        const assigneeChoicesUrl = config.assigneeChoicesUrl ? config.assigneeChoicesUrl(item) : null;
        let assigneeRow = null;
        if (assignee || (canAssign && (assigneeChoices.length || assigneeChoicesUrl))) {
            assigneeRow = document.createElement("div");
            assigneeRow.className = "kanban-pop-assignee";
            let avatar = document.createElement("span");
            avatar.className = "kanban-card-avatar";
            if (assignee) sdKanbanAvatar(avatar, assignee);
            else {
                let icon = document.createElement("i");
                icon.className = "bi bi-person";
                avatar.appendChild(icon);
            }
            assigneeRow.appendChild(avatar);
            let name = document.createElement("span");
            name.className = "kanban-pop-assignee-name";
            name.textContent = assignee || i18n.unassigned || "Не назначен";
            assigneeRow.appendChild(name);
            pop.appendChild(assigneeRow);
        }

        if (canAssign && (assigneeChoices.length || assigneeChoicesUrl)) {
            let choices = document.createElement("div");
            choices.className = "sd-pop-assignee-choices";
            choices.setAttribute("role", "status");
            pop.appendChild(choices);
            const addChoice = function (id, name, team) {
                let button = document.createElement("button");
                button.type = "button";
                button.className = "sd-pop-assignee-choice";
                button.title = name;
                button.setAttribute("aria-label", name);
                const isCurrent = id == null
                    ? item.assigneeKey == null
                    : String(item.assigneeKey) === String(id);
                if (isCurrent) button.classList.add("sd-pop-assignee-choice-current");

                let avatar = document.createElement("span");
                avatar.className = "kanban-card-avatar";
                if (team) {
                    avatar.classList.add("sd-pop-team-avatar");
                    let icon = document.createElement("i");
                    icon.className = "bi bi-people-fill";
                    avatar.appendChild(icon);
                } else if (id == null) {
                    let icon = document.createElement("i");
                    icon.className = "bi bi-person";
                    avatar.appendChild(icon);
                } else {
                    sdKanbanAvatar(avatar, name);
                }
                button.appendChild(avatar);
                button.addEventListener("click", function (event) {
                    event.preventDefault();
                    event.stopPropagation();
                    st.controller.changeProperties(["assigneeKey"], [item], [id]);
                });
                choices.appendChild(button);
            };

            const renderChoices = function (availableChoices) {
                choices.textContent = "";
                choices.removeAttribute("aria-busy");
                if (!availableChoices.length) {
                    if (!assignee && assigneeRow && assigneeRow.parentNode)
                        assigneeRow.parentNode.removeChild(assigneeRow);
                    if (choices.parentNode) choices.parentNode.removeChild(choices);
                    positionPopup(pop, anchor);
                    return;
                }
                if (assignee)
                    addChoice(null, i18n.unassigned || "Не назначен", false);
                for (const choice of availableChoices)
                    addChoice(choice.id, choice.name, !!choice.team);
                positionPopup(pop, anchor);
            };

            if (assigneeChoicesUrl && !assigneeChoices.length) {
                choices.setAttribute("aria-busy", "true");
                choices.textContent = i18n.assigneeChoicesLoading || "Загрузка исполнителей…";
                fetch(assigneeChoicesUrl, { credentials: "same-origin" })
                    .then(function (response) {
                        return response.json().then(function (data) {
                            if (!response.ok)
                                throw new Error(data && data.message || "Не удалось загрузить список исполнителей");
                            if (!Array.isArray(data))
                                throw new Error("Сервер вернул некорректный список исполнителей");
                            return data;
                        });
                    })
                    .then(function (availableChoices) {
                        if (st.popupGeneration !== popupGeneration || st.popCard !== anchor || !anchor.isConnected)
                            return;
                        renderChoices(availableChoices);
                    })
                    .catch(function (error) {
                        if (st.popupGeneration !== popupGeneration || st.popCard !== anchor || !anchor.isConnected)
                            return;
                        choices.removeAttribute("aria-busy");
                        choices.textContent = i18n.assigneeChoicesError || "Не удалось загрузить список исполнителей";
                        console.error("Не удалось загрузить список исполнителей", error);
                        positionPopup(pop, anchor);
                    });
            } else {
                renderChoices(assigneeChoices);
            }
        }

        // tags
        if (item.tags && item.tags.length) {
            let tags = document.createElement("div");
            tags.className = "kanban-pop-tags";
            for (const tag of item.tags) {
                let badge = document.createElement("span");
                badge.className = "kanban-card-tag badge rounded-pill " + sdKanbanBadgeClasses(tag.idColor, "secondary");
                badge.textContent = tag.name;
                tags.appendChild(badge);
            }
            pop.appendChild(tags);
        }

        const renderPinnedMessages = function (messages, pins) {
            if (!Array.isArray(messages) || !messages.length) return;
            let counter = null;
            let content = document.createElement("div");
            content.className = "kanban-pop-desc kanban-pop-pinned-message ql-editor ql-bubble";
            let updateMessage = function () {
                const index = pins.index;
                let message = messages[index] && typeof messages[index].message === "string"
                    ? messages[index].message : "";
                let clean = sdKanbanSanitizeHtml(message);
                let probe = document.createElement("div");
                probe.innerHTML = clean;
                content.innerHTML = probe.textContent.trim() ? clean : "";
                if (counter) counter.textContent = (index + 1) + " / " + messages.length;
                positionPopup(pop, anchor);
            };
            let section = document.createElement("div");
            section.className = "kanban-pop-pinned";
            let header = document.createElement("div");
            header.className = "kanban-pop-pinned-header";
            let title = document.createElement("span");
            title.className = "kanban-pop-pinned-title";
            title.textContent = i18n.pinnedMessagesTitle || "Закреплённое сообщение";
            header.appendChild(title);
            if (messages.length > 1) {
                let navigation = document.createElement("div");
                navigation.className = "kanban-pop-pinned-navigation";
                let previous = document.createElement("button");
                previous.type = "button";
                previous.className = "kanban-pop-pinned-nav";
                previous.title = i18n.previousPinnedMessage || "Предыдущее сообщение";
                previous.setAttribute("aria-label", previous.title);
                let previousIcon = document.createElement("i");
                previousIcon.className = "bi bi-chevron-left";
                previous.appendChild(previousIcon);
                previous.addEventListener("click", function (event) {
                    event.preventDefault();
                    event.stopPropagation();
                    pins.index = (pins.index + messages.length - 1) % messages.length;
                    updateMessage();
                });
                counter = document.createElement("span");
                counter.className = "kanban-pop-pinned-count";
                counter.setAttribute("aria-live", "polite");
                let next = document.createElement("button");
                next.type = "button";
                next.className = "kanban-pop-pinned-nav";
                next.title = i18n.nextPinnedMessage || "Следующее сообщение";
                next.setAttribute("aria-label", next.title);
                let nextIcon = document.createElement("i");
                nextIcon.className = "bi bi-chevron-right";
                next.appendChild(nextIcon);
                next.addEventListener("click", function (event) {
                    event.preventDefault();
                    event.stopPropagation();
                    pins.index = (pins.index + 1) % messages.length;
                    updateMessage();
                });
                navigation.appendChild(previous);
                navigation.appendChild(counter);
                navigation.appendChild(next);
                header.appendChild(navigation);
            }
            section.appendChild(header);
            section.appendChild(content);
            pop.appendChild(section);
            updateMessage();
        };
        const pinnedMessagesUrl = config.pinnedMessagesUrl ? config.pinnedMessagesUrl(item) : null;
        if (pinnedMessagesUrl) {
            let pinnedMessagesStatus = document.createElement("div");
            pinnedMessagesStatus.className = "kanban-pop-desc-loading";
            pinnedMessagesStatus.setAttribute("role", "status");
            pinnedMessagesStatus.textContent = i18n.pinnedMessagesLoading || "Загрузка закреплённых сообщений…";
            pop.appendChild(pinnedMessagesStatus);
            const pins = popupPins(st, anchor, pinnedMessagesUrl);
            pins.request
                .then(function (messages) {
                    if (st.popupGeneration !== popupGeneration || st.popCard !== anchor || !anchor.isConnected)
                        return;
                    if (pinnedMessagesStatus.parentNode)
                        pinnedMessagesStatus.parentNode.removeChild(pinnedMessagesStatus);
                    renderPinnedMessages(messages, pins);
                    positionPopup(pop, anchor);
                })
                .catch(function (error) {
                    if (st.popupPins === pins) st.popupPins = null;
                    if (st.popupGeneration !== popupGeneration || st.popCard !== anchor || !anchor.isConnected)
                        return;
                    pinnedMessagesStatus.textContent =
                        i18n.pinnedMessagesError || "Не удалось загрузить закреплённые сообщения";
                    console.error("Не удалось загрузить закреплённые сообщения", error);
                    positionPopup(pop, anchor);
                });
        } else {
            st.popupPins = null;
        }

        if (config.comment) {
            let composer = document.createElement("div");
            composer.className = "sd-pop-comment";

            let input = document.createElement("textarea");
            input.rows = 2;
            input.placeholder = i18n.commentPlaceholder || "Написать в переписку…";
            input.setAttribute("aria-label", input.placeholder);

            let send = popButton("sd-pop-comment-send", "bi bi-send", i18n.sendComment || "Отправить",
                    i18n.sendComment || "Отправить", function () {
                let popped = st.popCard;
                let message = input.value.trim();
                if (!popped || !message) return;
                st.controller.changeProperties([config.comment], [item], [message]);
                input.value = "";
                send.disabled = true;
                input.focus();
            });
            send.disabled = true;
            input.addEventListener("input", function () {
                send.disabled = !input.value.trim();
            });
            input.addEventListener("keydown", function (event) {
                event.stopPropagation();
                if (event.key === "Enter" && !event.shiftKey) {
                    event.preventDefault();
                    send.click();
                }
            });
            input.addEventListener("mousedown", function (event) { event.stopPropagation(); });
            input.addEventListener("dblclick", function (event) { event.stopPropagation(); });

            composer.appendChild(input);
            composer.appendChild(send);
            pop.appendChild(composer);
        }

        let deleteLabel = i18n.delete || "Delete";
        let actions = document.createElement("div");
        actions.className = "kanban-pop-actions";
        if (!config.canDelete || config.canDelete(item))
            actions.appendChild(popButton("kanban-pop-delete", "bi bi-trash", "", deleteLabel, function () {
                let popped = st.popCard;
                hidePopup(st);
                if (popped) st.controller.changeProperty("delete", popped[key]);
            }));
        pop.appendChild(actions);

        // position next to the card (fixed → not clipped by the board/column overflow), flipping to
        // the card's left and clamping vertically so it always stays on-screen
        pop.style.display = "block";
        positionPopup(pop, anchor);
        st.popCard = anchor;
    }

    // связи карточки на доске: наведённая (sd-link-src), её подзадачи (sd-link-sub) и её родитель,
    // если наведена подзадача (sd-link-parent); подсвечиваются только отрисованные карточки
    const LINK_CLASSES = ["sd-link-src", "sd-link-sub", "sd-link-parent"];

    function sameKey(a, b) { return a != null && b != null && String(a) === String(b); }

    function parentOf(item) { return config.parentKey ? config.parentKey(item) : null; }
    function idOf(item) { return config.id ? config.id(item) : null; }

    function clearLinked(card) {
        const root = card.closest(".sd-board");
        if (!root) return;
        for (const cls of LINK_CLASSES)
            for (const node of root.querySelectorAll("." + cls)) node.classList.remove(cls);
    }

    function markLinked(card) {
        clearLinked(card);
        const root = card.closest(".sd-board");
        const item = card[key];
        if (!root || !item || idOf(item) == null) return;
        card.classList.add("sd-link-src");
        const parentId = parentOf(item);
        for (const node of root.querySelectorAll(".kanban-card")) {
            const other = node[key];
            if (!other || node === card) continue;
            if (sameKey(parentOf(other), idOf(item))) node.classList.add("sd-link-sub");
            else if (sameKey(idOf(other), parentId)) node.classList.add("sd-link-parent");
        }
    }

    // клик по счётчику подзадач: на доске остаются эта задача и её подзадачи; повторный клик — вся доска
    function toggleFamily(st, item) {
        const id = config.id ? config.id(item) : null;
        if (id == null) return;
        hidePopup(st);
        st.family = sameKey(st.family, id) ? null : id;
        st.relayout();
    }

    function buildCard(st, item) {
        let card = document.createElement("div");
        card.classList.add("kanban-card");
        card.classList.add("card");
        // Delay the single-click update so it cannot replace the card before native dblclick fires.
        let clickTimer = null;
        card.addEventListener("click", function (event) {
            if (event.detail > 1) {
                if (clickTimer !== null) window.clearTimeout(clickTimer);
                clickTimer = null;
                return;
            }
            clickTimer = window.setTimeout(function () {
                clickTimer = null;
                st.controller.changeObject(card[key], true, card);
                st.controller.changeProperty("openChat", card[key]);
                showPopup(st, card[key], card);
            }, 350);
        });
        card.addEventListener("dblclick", function () {
            if (clickTimer !== null) window.clearTimeout(clickTimer);
            clickTimer = null;
            hidePopup(st);
            st.controller.changeProperty("edit", card[key]);
        });
        card.addEventListener("mouseenter", function () { markLinked(card); });
        card.addEventListener("mouseleave", function () { clearLinked(card); });
        fillCard(st, card, item);
        return card;
    }

    function cardSignature(item) {
        return JSON.stringify([config.header(item), config.subtitle(item),
            config.text ? config.text(item) : null, config.created(item), config.due(item),
            config.assignee(item), item.tags, item.idColorPriority,
            config.assigneeChoices ? config.assigneeChoices(item) : null,
            config.assigneeChoicesUrl ? config.assigneeChoicesUrl(item) : null,
            config.pinnedMessagesUrl ? config.pinnedMessagesUrl(item) : null,
            config.canAssign ? config.canAssign(item) : false,
            config.subtasks ? config.subtasks(item) : null, config.parent ? config.parent(item) : null,
            parentOf(item), config.waiting ? config.waiting(item) : null,
            config.badge ? config.badge(item) : null,
            config.watcherOnly ? config.watcherOnly(item) : false]);
    }

    function fillCard(st, card, item) {
        card[key] = item;
        card.classList.toggle("sd-card-muted", !!(config.muted && config.muted(item)));

        const signature = cardSignature(item);
        if (card.kanbanSignature === signature) return;
        card.kanbanSignature = signature;

        for (const cls of Array.from(card.classList))
            if (cls.indexOf("text-bg-") === 0) card.classList.remove(cls);
        if (item.idColorPriority) card.classList.add("text-bg-" + sdKanbanBaseColor(item.idColorPriority));

        while (card.lastElementChild) card.removeChild(card.lastElementChild);

        let header = config.header(item);
        if (header) {
            let h = document.createElement("h5");
            h.classList.add("kanban-card-header");
            h.classList.add("card-header");
            h.textContent = header;
            card.appendChild(h);
        }

        let content = document.createElement("ul");
        content.classList.add("kanban-card-content");
        content.classList.add("list-group");
        content.classList.add("list-group-flush");
        card.appendChild(content);

        let body = document.createElement("li");
        body.classList.add("kanban-card-body");
        body.classList.add("list-group-item");
        content.appendChild(body);

        // creation date at the top — same format as the due date, never highlighted
        let created = config.created(item);
        if (created)
            body.appendChild(sdKanbanDateRow("kanban-card-created", created, false));

        let subtitle = config.subtitle(item);
        if (subtitle) {
            let s = document.createElement("h6");
            s.classList.add("kanban-card-subtitle");
            s.classList.add("card-title");
            s.classList.add("text-body-secondary");
            s.textContent = subtitle;
            body.appendChild(s);
        }

        // задача, которую создал сам пользователь, но назначил не своей команде (TaskBoardAccess.authoredOutsideTeam)
        let badge = config.badge ? config.badge(item) : null;
        if (badge) {
            let b = document.createElement("span");
            b.className = "sd-card-authored badge rounded-pill";
            let icon = document.createElement("i");
            icon.className = "bi bi-person-check";
            b.appendChild(icon);
            let txt = document.createElement("span");
            txt.textContent = badge;
            b.appendChild(txt);
            b.title = "Вы создали эту задачу, но назначили её не своей команде";
            body.appendChild(b);
        }

        if (config.watcherOnly && config.watcherOnly(item)) {
            let watch = document.createElement("span");
            watch.className = "sd-card-watch badge rounded-pill";
            watch.title = "Вы подписаны на эту задачу, но не ведёте её";
            watch.setAttribute("aria-label", watch.title);
            let eye = document.createElement("i");
            eye.className = "bi bi-eye";
            eye.setAttribute("aria-hidden", "true");
            watch.appendChild(eye);
            body.appendChild(watch);
        }

        let text = config.text ? config.text(item) : null;
        if (text != null && text !== "") {
            let t = document.createElement("div");
            t.classList.add("kanban-card-text");
            t.classList.add("card-text");
            t.textContent = text;
            body.appendChild(t);
        }

        // подзадача — строка с родительской задачей под названием
        let parent = config.parent ? config.parent(item) : null;
        if (parent) {
            let p = document.createElement("div");
            p.className = "sd-card-parent";
            let icon = document.createElement("i");
            icon.className = "bi bi-arrow-return-right";
            p.appendChild(icon);
            let name = document.createElement("span");
            name.textContent = parent;
            p.appendChild(name);
            p.title = "Подзадача задачи " + parent + " — перейти к задаче";
            // клик не должен открыть попап подзадачи
            p.addEventListener("click", function (e) {
                e.stopPropagation();
                const pid = parentOf(item);
                if (pid != null && st.reveal) st.reveal(pid);
            });
            body.appendChild(p);
        }

        // связь задач не даёт начать — замок «ждёт #41»
        let waiting = config.waiting ? config.waiting(item) : null;
        if (waiting) {
            let w = document.createElement("span");
            w.className = "sd-card-waiting badge rounded-pill";
            let icon = document.createElement("i");
            icon.className = "bi bi-lock-fill";
            w.appendChild(icon);
            let txt = document.createElement("span");
            txt.textContent = "ждёт " + waiting;
            w.appendChild(txt);
            w.title = "Начать можно после задач " + waiting + " (связи задач)";
            body.appendChild(w);
        }

        // у задачи есть подзадачи — значок со счётчиком «закрыто / всего»; все закрыты — зелёный
        let subtasks = config.subtasks ? config.subtasks(item) : null;
        if (subtasks) {
            let s = document.createElement("span");
            s.className = "sd-card-subtasks badge rounded-pill";
            if (subtasks.done >= subtasks.total) s.classList.add("sd-done");
            let icon = document.createElement("i");
            icon.className = "bi bi-diagram-3";
            s.appendChild(icon);
            let count = document.createElement("span");
            count.textContent = subtasks.done + " / " + subtasks.total;
            s.appendChild(count);
            s.title = "Подзадачи: закрыто " + subtasks.done + " из " + subtasks.total
                + ". Нажмите, чтобы оставить на доске только эту задачу и её подзадачи";
            // клик по счётчику — фильтр, а не открытие карточки
            s.addEventListener("click", function (e) { e.stopPropagation(); toggleFamily(st, card[key]); });
            s.addEventListener("dblclick", function (e) { e.stopPropagation(); });
            body.appendChild(s);
        }

        if (item.tags) {
            let tags = document.createElement("li");
            tags.classList.add("kanban-card-tags");
            tags.classList.add("list-group-item");
            for (const tag of item.tags) {
                let badge = document.createElement("span");
                badge.className = "kanban-card-tag badge rounded-pill " + sdKanbanBadgeClasses(tag.idColor, "secondary");
                badge.textContent = tag.name;
                tags.appendChild(badge);
            }
            content.appendChild(tags);
        }

        // assignee block: only when someone is assigned, shown with an initials avatar
        let assignee = config.assignee(item);
        if (assignee) {
            let li = document.createElement("li");
            li.classList.add("kanban-card-assigned");
            li.classList.add("list-group-item");
            let avatar = document.createElement("span");
            avatar.classList.add("kanban-card-avatar");
            sdKanbanAvatar(avatar, assignee);
            li.appendChild(avatar);
            let name = document.createElement("span");
            name.classList.add("kanban-card-assigned-name");
            name.textContent = assignee;
            li.appendChild(name);
            content.appendChild(li);
        }

        let due = config.due(item);
        if (due) {
            let overdue = moment(due).isBefore(moment(), "day");
            let footer = sdKanbanDateRow("kanban-card-due", due, overdue);
            footer.classList.add("card-footer");
            card.appendChild(footer);
        }
    }

    // Заголовок колонки: название, счётчик (с лимитом — «n / limit»), цветная полоса, «+».
    function buildHeader(st, status) {
        let statusHeader = document.createElement("div");
        statusHeader.classList.add("kanban-status-header");

        let statusName = document.createElement("div");
        statusName.classList.add("kanban-status-name");
        statusName.classList.add("h5");
        statusName.textContent = status.name;
        statusHeader.appendChild(statusName);

        // count badge (how many cards are in this column)
        let statusCount = document.createElement("span");
        statusCount.classList.add("kanban-status-count");
        statusCount.classList.add("badge");
        statusCount.classList.add("rounded-pill");
        statusHeader.appendChild(statusCount);

        // цвет колонки (доска Service Desk: color колонки, TaskColor id) — полосой над заголовком
        if (status.color)
            statusHeader.style.borderTop = "3px solid var(--bs-" + sdKanbanBaseColor(status.color) + ")";

        // «+» пишет id колонки в свойство строки config.createStatus: строка — первая карточка колонки
        // (вызова действия формы из компонента на 6.2 нет), в пустой колонке — null.
        if (!status.closed && config.createStatus && st.canCreateStatus !== false) {
            let statusNew = document.createElement("button");
            statusNew.classList.add("kanban-status-new");
            statusNew.classList.add("btn");
            statusNew.classList.add("btn-light");
            statusNew.title = "Новая задача в колонке";
            statusNew.innerHTML = "<i class=\"bi bi-plus\"></i>";
            statusHeader.appendChild(statusNew);
            statusNew.addEventListener("click", function (e) {
                e.stopPropagation();
                const row = (st.list && st.list[0]) || null;
                st.controller.changeProperties([config.createStatus], [row], [status.id]);
            });
        }
        return { header: statusHeader, count: statusCount };
    }

    // Тело колонки (контейнер dragula) и, при config.archived, под ним раздел «Архив (n)» — как в
    // YouGile: свёрнут, раскрывается щелчком; его карточки не в контейнере dragula, поэтому не
    // перетаскиваются. Открытость раздела помнится по колонке и дорожке между перестройками.
    function newBody(element, status, lane, parent) {
        const id = String(status.id) + "|" + lane;
        let body = document.createElement("div");
        body.classList.add("kanban-status-body");
        body.status = status;
        body.lane = lane;
        element.drake.containers.push(body);
        parent.appendChild(body);
        const col = { body: body, column: String(status.id) };
        if (config.archived) {
            const open = element.sdArchiveOpen || (element.sdArchiveOpen = {});
            let wrap = document.createElement("div");
            wrap.classList.add("sd-archive");
            let toggle = document.createElement("button");
            toggle.type = "button";
            toggle.classList.add("sd-archive-toggle");
            let caret = document.createElement("i");
            let label = document.createElement("span");
            toggle.appendChild(caret);
            toggle.appendChild(label);
            let list = document.createElement("div");
            list.classList.add("sd-archive-list");
            const show = function (forced) {
                const isOpen = forced || open[id];
                caret.className = isOpen ? "bi bi-chevron-down" : "bi bi-chevron-right";
                list.style.display = isOpen ? "" : "none";
            };
            toggle.addEventListener("click", function (e) {
                e.stopPropagation();
                open[id] = !open[id];
                show();
            });
            show();
            wrap.appendChild(toggle);
            wrap.appendChild(list);
            parent.appendChild(wrap);
            col.archive = { wrap: wrap, list: list, label: label, show: show };
        }
        element.kanbanCols[id] = col;
        return body;
    }

    // карточки в контейнер по порядку: лишние — вон, недостающие — на место
    function fill(container, wanted) {
        let ref = container.firstChild;
        for (const node of wanted) {
            if (ref === node) { ref = ref.nextSibling; continue; }
            container.insertBefore(node, ref);
        }
        while (ref) {
            const next = ref.nextSibling;
            container.removeChild(ref);
            ref = next;
        }
    }

    // lanes — null (обычная доска) или [{key, name}] — дорожки по исполнителю. Дорожки — CSS grid:
    // строка заголовков колонок, затем на каждую дорожку подпись во всю ширину и по ячейке на
    // колонку. Ячейка — отдельный контейнер dragula с body.lane; перенос — только внутри дорожки.
    function buildScaffold(element, st, statuses, lanes) {
        const board = element.kanban;
        hidePopup(st);
        while (board.lastElementChild) board.removeChild(board.lastElementChild);
        element.drake.containers.length = 0;
        element.kanbanNodes = [];
        element.kanbanCols = {};
        element.kanbanHeads = {};

        board.classList.toggle("sd-lanes", !!lanes);
        board.style.gridTemplateColumns = lanes ? "repeat(" + statuses.length + ", 16em)" : "";

        if (!lanes) {
            statuses.forEach(function (status, i) {
                let statusDiv = document.createElement("div");
                statusDiv.classList.add("kanban-status");
                if (i) statusDiv.classList.add("border-start");
                if (status.closed) statusDiv.classList.add("kanban-status-closed");
                const head = buildHeader(st, status);
                statusDiv.appendChild(head.header);
                newBody(element, status, "", statusDiv);
                board.appendChild(statusDiv);
                element.kanbanHeads[String(status.id)] = { count: head.count, status: status };
            });
            return;
        }

        statuses.forEach(function (status) {
            let cell = document.createElement("div");
            cell.classList.add("kanban-status", "sd-head-cell");
            if (status.closed) cell.classList.add("kanban-status-closed");
            const head = buildHeader(st, status);
            cell.appendChild(head.header);
            board.appendChild(cell);
            element.kanbanHeads[String(status.id)] = { count: head.count, status: status };
        });
        lanes.forEach(function (lane) {
            let title = document.createElement("div");
            title.classList.add("sd-lane-title");
            let avatar = document.createElement("span");
            avatar.classList.add("kanban-card-avatar");
            sdKanbanAvatar(avatar, lane.name);
            title.appendChild(avatar);
            let name = document.createElement("span");
            name.textContent = lane.name;
            title.appendChild(name);
            let count = document.createElement("span");
            count.classList.add("sd-lane-count");
            title.appendChild(count);
            lane.countEl = count;
            board.appendChild(title);
            statuses.forEach(function (status) {
                let cell = document.createElement("div");
                cell.classList.add("kanban-status", "sd-lane-cell");
                if (status.closed) cell.classList.add("kanban-status-closed");
                newBody(element, status, lane.key, cell);
                board.appendChild(cell);
            });
        });
        element.kanbanLaneList = lanes;
    }

    function laneOf(item) {
        if (!config.lane) return "";
        const l = config.lane(item);
        return l ? String(l.key) : "";
    }

    function layout(element) {
        const cols = element.kanbanCols;
        const lanesOn = !!element.kanbanLanes;
        const byCol = {};
        for (const node of element.kanbanNodes) {
            const lane = lanesOn ? laneOf(node[key]) : "";
            let id = String(node[key].status) + "|" + lane;
            if (cols[id]) node.kanbanColumn = id;
            else id = node.kanbanColumn;
            if (!id) continue;
            (byCol[id] || (byCol[id] = [])).push(node);
        }
        // фильтр «задача и её подзадачи» (toggleFamily): остальные карточки скрыты, в том числе архивные;
        // если задачи уже нет на доске — фильтр снимается
        const st = element.kanbanPop;
        let fam = st && st.family != null ? st.family : null;
        if (fam != null && !element.kanbanNodes.some(function (n) { return sameKey(idOf(n[key]), fam); })) {
            fam = null;
            if (st) st.family = null;
        }
        const inFamily = function (item) {
            return fam != null && (sameKey(idOf(item), fam) || sameKey(parentOf(item), fam));
        };
        for (const node of element.kanbanNodes) {
            const item = node[key];
            node.classList.toggle("sd-family-hidden", fam != null && !inFamily(item));
            const badge = node.querySelector(".sd-card-subtasks");
            if (badge) badge.classList.toggle("sd-family-on", fam != null && sameKey(idOf(item), fam));
        }
        const perColumn = {};
        const perLane = {};
        // нагрузка исполнителя дорожки (config.laneStats) — по любой его карточке: цифры одни
        const laneStat = {};
        if (lanesOn && config.laneStats)
            for (const node of element.kanbanNodes) {
                const l = laneOf(node[key]);
                if (l && !laneStat[l]) laneStat[l] = config.laneStats(node[key]);
            }
        for (const id in cols) {
            const col = cols[id];
            const body = col.body;
            const all = byCol[id] || [];
            // архивные — в раздел «Архив» колонки; в счётчик, лимит и дорожку не входят
            const wanted = [];
            const archived = [];
            for (const node of all)
                (col.archive && config.archived(node[key]) ? archived : wanted).push(node);
            fill(body, wanted);
            if (col.archive) {
                fill(col.archive.list, archived);
                col.archive.label.textContent = "Архив (" + archived.length + ")";
                // при фильтре раздел виден, только если в нём подзадачи фильтруемой задачи — и открыт
                const visible = fam == null ? archived.length
                    : archived.filter(function (n) { return inFamily(n[key]); }).length;
                col.archive.wrap.style.display = visible ? "" : "none";
                col.archive.show(visible > 0 && fam != null);
            }
            perColumn[col.column] = (perColumn[col.column] || 0) + wanted.length;
            perLane[body.lane] = (perLane[body.lane] || 0) + wanted.length;
        }
        // счётчик колонки; с лимитом — «n / limit», сверх лимита — красным (как WIP-лимит в YouGile)
        for (const colId in element.kanbanHeads) {
            const h = element.kanbanHeads[colId];
            const n = perColumn[colId] || 0;
            const limit = h.status.limit;
            h.count.textContent = limit ? n + " / " + limit : n;
            h.count.classList.toggle("sd-over-limit", !!limit && n > limit);
        }
        if (lanesOn && element.kanbanLaneList)
            for (const lane of element.kanbanLaneList) {
                if (!lane.countEl) continue;
                const s = laneStat[lane.key];
                // «7 в работе · 2 просрочено», сверх порога — красным; без нагрузки — число карточек
                lane.countEl.classList.toggle("sd-lane-over", !!(s && s.over));
                if (!s) { lane.countEl.textContent = perLane[lane.key] || 0; continue; }
                lane.countEl.textContent = (s.open || 0) + " в работе";
                if (s.overdue) {
                    const od = document.createElement("span");
                    od.className = "sd-lane-overdue";
                    od.textContent = " · " + s.overdue + " просрочено";
                    lane.countEl.appendChild(od);
                }
                if (s.over) lane.countEl.appendChild(document.createTextNode(" · перегрузка"));
            }
    }

    // Дорожки из строк, которые выбрал сервер: по одной на исполнителя, по имени, «без
    // исполнителя» — последней. Это раскладка по блокам, а не отбор строк.
    function lanesOf(list) {
        const seen = {};
        const lanes = [];
        for (const item of list) {
            // архивная карточка дорожку не заводит: дорожка из одного архива — пустая
            if (config.archived && config.archived(item)) continue;
            const l = config.lane(item);
            const k = l ? String(l.key) : "";
            if (seen[k]) continue;
            seen[k] = true;
            lanes.push({ key: k, name: l && l.name ? l.name : "" });
        }
        lanes.sort(function (a, b) {
            if (!a.key !== !b.key) return a.key ? -1 : 1;
            return a.name.localeCompare(b.name);
        });
        return lanes;
    }

    const AUTO_SCROLL_EDGE = 48;
    const AUTO_SCROLL_STEP = 14;

    function startAutoScroll(element) {
        stopAutoScroll(element);
        const scroll = { x: 0, y: 0, frame: 0 };
        scroll.onMove = function (e) {
            const p = e.touches && e.touches.length ? e.touches[0] : e;
            scroll.x = p.clientX;
            scroll.y = p.clientY;
        };
        scroll.tick = function () {
            const host = element;
            const hostRect = host.getBoundingClientRect();
            if (scroll.y >= hostRect.top && scroll.y <= hostRect.bottom) {
                if (scroll.x > hostRect.left && scroll.x < hostRect.left + AUTO_SCROLL_EDGE)
                    host.scrollLeft -= AUTO_SCROLL_STEP;
                else if (scroll.x < hostRect.right && scroll.x > hostRect.right - AUTO_SCROLL_EDGE)
                    host.scrollLeft += AUTO_SCROLL_STEP;
            }

            for (const id in element.kanbanCols) {
                const body = element.kanbanCols[id].body;
                const r = body.getBoundingClientRect();
                if (scroll.x < r.left || scroll.x > r.right) continue;
                if (scroll.y > r.bottom - AUTO_SCROLL_EDGE && scroll.y < r.bottom + AUTO_SCROLL_EDGE)
                    body.scrollTop += AUTO_SCROLL_STEP;
                else if (scroll.y < r.top + AUTO_SCROLL_EDGE && scroll.y > r.top - AUTO_SCROLL_EDGE)
                    body.scrollTop -= AUTO_SCROLL_STEP;
                break;
            }
            scroll.frame = requestAnimationFrame(scroll.tick);
        };
        document.addEventListener("mousemove", scroll.onMove);
        document.addEventListener("touchmove", scroll.onMove);
        scroll.frame = requestAnimationFrame(scroll.tick);
        element.kanbanAutoScroll = scroll;
    }

    function stopAutoScroll(element) {
        const scroll = element.kanbanAutoScroll;
        if (!scroll) return;
        cancelAnimationFrame(scroll.frame);
        document.removeEventListener("mousemove", scroll.onMove);
        document.removeEventListener("touchmove", scroll.onMove);
        element.kanbanAutoScroll = null;
    }

    return {
        render: function (element, controller) {
            element.classList.add("kanban-host");
            let board = document.createElement("div");
            board.classList.add("kanban");
            board.classList.add(key + "-kanban"); // entity hook for any board-specific css
            board.classList.add("sd-board"); // оформление доски Service Desk (sdkanban.css)
            element.appendChild(board);
            element.kanban = board;
            element.kanbanNodes = [];
            element.kanbanCols = {};
            element.kanbanStatuses = null;
            element.kanbanOptionStatuses = null;

            // single popup, reused for every card. Appended to <body> (not `element`) so it
            // escapes the form's stacking contexts and panel/column overflow — otherwise the form's
            // own panels and filter fields paint over it. Fixed-positioned next to the clicked card.
            if (element.kanbanPop && element.kanbanPop.pop && element.kanbanPop.pop.parentNode)
                element.kanbanPop.pop.parentNode.removeChild(element.kanbanPop.pop); // guard a re-render
            let pop = document.createElement("div");
            pop.className = "kanban-pop";
            pop.style.display = "none";
            document.body.appendChild(pop);
            const st = { pop: pop, popCard: null, popupGeneration: 0, controller: controller, i18n: {}, family: null };
            // перестройка раскладки без новых данных (фильтр по задаче, toggleFamily)
            st.relayout = function () { layout(element); };
            // прокрутка к карточке задачи id; если она в свёрнутом архиве своей колонки — архив раскрывается
            st.reveal = function (id) {
                const target = element.kanbanNodes.find(function (n) { return sameKey(idOf(n[key]), id); });
                if (!target) return;
                const wrap = target.closest(".sd-archive");
                if (wrap && wrap.querySelector(".sd-archive-list").style.display === "none")
                    wrap.querySelector(".sd-archive-toggle").click();
                target.scrollIntoView({ block: "nearest", inline: "center", behavior: "smooth" });
            };
            // any scroll inside the board (capture also catches the column bodies) dismisses the popup,
            // since it's fixed-positioned and would otherwise float away from its card
            board.addEventListener("scroll", function () { hidePopup(st); }, true);
            // the popup opens on a card click, so a click anywhere outside it closes it. A click on
            // a card is skipped here (that card's own handler reopens the popup for it).
            const onDocClick = function (e) {
                if (st.pop.style.display === "none") return;
                if (st.pop.contains(e.target)) return;
                if (e.target.closest && e.target.closest(".kanban-card")) return;
                hidePopup(st);
            };
            document.addEventListener("click", onDocClick);
            element.kanbanDocClick = onDocClick;
            element.kanbanPop = st;

            if (element.drake) element.drake.destroy();
            // A column whose status is closed (status.closed) shows what was finished lately.
            // В отличие от kanban.js, из закрытой колонки («Выполнено», «Отменено») карточку
            // переносить можно — задачу переоткрывают с доски, как в YouGile; куда именно пускает,
            // решает config.canDrop (правила смены статусов, nextStatuses). A card is
            // dropped into it only when config.canClose allows that card: closing belongs to the
            // item's own flow (a task with a form closes by finishing the form), and a drop would
            // bypass it — except for whom the host lets close from the board.
            // A column the workflow does not allow for this card (config.canDrop) refuses the drop
            // while it is still being dragged, instead of the server refusing it after the drop;
            // reordering inside the card's own column is not a status change and is always allowed.
            element.drake = dragula({
                moves: function (el) {
                    if (config.prepareDrop && el && el[key]) config.prepareDrop(el[key]);
                    return true;
                },
                revertOnSpill: true,
                accepts: function (el, target, source) {
                    if (target === source) return true;
                    // из дорожки в дорожку не переносим: это смена исполнителя, а не колонки
                    if (target.lane !== source.lane) return false;
                    if (target.status && target.status.closed
                            && !(config.canClose && el[key] && config.canClose(el[key])))
                        return false;
                    if (!config.canDrop || !el[key]) return true;
                    // третьим — сама колонка: доске Service Desk (storetaskboard.js) нужен её статус
                    return config.canDrop(el[key], target.status.id, target.status);
                }
            });

            element.drake.on("drop", function (el, target) {
                if (!target || !target.status) return;
                // one changeProperties batch (orders first, status last) = one server request;
                // separate changeProperty calls would each go out as a request of their own.
                let batch = { properties: [], objects: [], values: [] };
                sdKanbanCollectReorder(batch, target.children, key, config.canReorder);
                if (el[key].status !== target.status.id) {
                    batch.properties.push("status");
                    batch.objects.push(el[key]);
                    batch.values.push(target.status.id);
                }
                if (batch.properties.length)
                    st.controller.changeProperties(batch.properties, batch.objects, batch.values);
            });

            // while dragging: hide the popup and scroll the board/column near their respective edges
            element.drake.on("drag", function () { hidePopup(st); startAutoScroll(element); });
            element.drake.on("dragend", function () { stopAutoScroll(element); });
        },

        update: function (element, controller, list, options) {
            const st = element.kanbanPop;
            st.controller = controller;
            st.list = list;
            if (options) {
                st.i18n = options.i18n || {};
                if (options.statuses) element.kanbanOptionStatuses = options.statuses;
                element.kanbanLanes = !!options.lanes;
                if (options.canCreateStatus !== undefined)
                    st.canCreateStatus = Number(options.canCreateStatus) !== 0;
            }

            const statuses = element.kanbanOptionStatuses || [];
            // дорожки (options.lanes) — по исполнителям из пришедших строк; новый исполнитель
            // на доске — новая дорожка, поэтому их состав входит в подпись каркаса
            const lanes = element.kanbanLanes && config.lane ? lanesOf(list) : null;
            const signature = JSON.stringify([statuses.map(function (s) {
                return [s.id, s.name, s.closed ? 1 : 0, s.color || "", s.limit || 0];
            }), lanes ? lanes.map(function (l) { return [l.key, l.name]; }) : null]);
            if (element.kanbanStatuses !== signature) {
                buildScaffold(element, st, statuses, lanes);
                element.kanbanStatuses = signature;
                controller.clearDiff();
            }

            const nodes = element.kanbanNodes;
            const held = {};
            controller.diff(list, function (type, index, item) {
                if (type === "remove") {
                    const node = nodes[index];
                    nodes.splice(index, 1);
                    if (!node) return;
                    if (st.popCard === node) hidePopup(st);
                    if (item && item.key != null) held[item.key] = node;
                    else if (node.parentNode) node.parentNode.removeChild(node);
                    return;
                }
                if (type === "add") {
                    const node = item && item.key != null ? held[item.key] : null;
                    if (node) {
                        delete held[item.key];
                        fillCard(st, node, item);
                    }
                    nodes.splice(index, 0, node || buildCard(st, item));
                    return;
                }
                const node = nodes[index];
                if (!node) {
                    nodes.splice(index, 0, buildCard(st, item));
                    return;
                }
                fillCard(st, node, item);
                if (st.popCard === node) showPopup(st, item, node);
            }, true, true);
            for (const k in held) {
                const node = held[k];
                if (st.popCard === node) hidePopup(st);
                if (node.parentNode) node.parentNode.removeChild(node);
            }

            layout(element);
        },

        clear: function (element, controller) {
            stopAutoScroll(element);
            if (element.drake) { element.drake.destroy(); element.drake = null; }
            if (element.kanbanDocClick) document.removeEventListener("click", element.kanbanDocClick);
            if (element.kanbanPop) {
                hidePopup(element.kanbanPop);
                // the popup lives on <body>; remove it so it doesn't outlive the board
                let p = element.kanbanPop.pop;
                if (p && p.parentNode) p.parentNode.removeChild(p);
            }
            if (controller && controller.clearDiff) controller.clearDiff();
            element.kanbanNodes = [];
            element.kanbanCols = {};
            element.kanbanStatuses = null;
            element.kanbanOptionStatuses = null;
        }
    };
}
