// TaskBoardChat reuses the Service Desk comment renderer (sdcomments.js) but has different
// action aliases: boardKanban already uses "delete" for deleting a task.
function sdInsertChatUnreadDivider(element, list) {
    if (!element.comments || !list || !list.length) return null;

    const unread = list.find(function (comment) { return comment.chatScrollTo; });
    if (!unread) return null;

    const target = element.comments.querySelector(
        '.cmt[data-id="' + unread.sdCommentId + '"]'
    );
    if (!target || !target.parentNode) return null;

    const divider = document.createElement("div");
    divider.className = "sd-chat-unread-divider";
    divider.setAttribute("role", "separator");
    const label = document.createElement("span");
    label.textContent = "Новые сообщения";
    divider.appendChild(label);
    target.parentNode.insertBefore(divider, target);
    return divider;
}

function sdScrollChatOnOpen(element, list, scrollOnNewMessage) {
    if (!list || !list.length) {
        element.chatNeedsInitialScroll = true;
        element.chatScrollGeneration = null;
        element.chatLastCommentId = null;
        return;
    }

    const lastCommentId = String(list[list.length - 1].sdCommentId);
    const generation = list[0].chatScrollGeneration;
    const newGeneration = generation !== undefined && generation !== null
        && generation !== element.chatScrollGeneration;
    const opening = element.chatNeedsInitialScroll || newGeneration;
    const newLastMessage = lastCommentId !== element.chatLastCommentId;
    element.chatLastCommentId = lastCommentId;
    if (!opening && (!scrollOnNewMessage || !newLastMessage)) return;

    element.chatScrollGeneration = generation;
    element.chatScrollRequest = (element.chatScrollRequest || 0) + 1;
    const request = element.chatScrollRequest;
    let attempts = 0;

    function scrollWhenVisible() {
        requestAnimationFrame(function () {
            if (element.chatScrollRequest !== request) return;
            if (!element.isConnected || !element.clientHeight) {
                if (++attempts < 12) scrollWhenVisible();
                return;
            }

            // После открытия старый разделитель не должен уводить от нового сообщения.
            const unread = opening && list.find(function (comment) { return comment.chatScrollTo; });
            const target = unread && element.comments.querySelector(
                '.cmt[data-id="' + unread.sdCommentId + '"]'
            );
            if (target) {
                const divider = target.previousElementSibling;
                const scrollTarget = divider
                    && divider.classList.contains("sd-chat-unread-divider")
                    ? divider
                    : target;
                scrollTarget.scrollIntoView({ behavior: "auto", block: "start" });
            } else {
                const last = element.comments.lastElementChild;
                if (last) {
                    last.scrollIntoView({ behavior: "auto", block: "end" });
                } else {
                    element.scrollTop = element.scrollHeight;
                }
            }
            element.chatNeedsInitialScroll = false;
        });
    }

    scrollWhenVisible();
}

// При обновлении список строится заново. Наблюдаем только за непрочитанными
// строками текущей ленты, включая появившиеся после открытия переписки.
function sdStopWatchingChatRead(element) {
    if (element.chatReadObserver) element.chatReadObserver.disconnect();
    element.chatReadObserver = null;
    if (element.chatReadVisibility) {
        document.removeEventListener("visibilitychange", element.chatReadVisibility);
        element.chatReadVisibility = null;
    }
}

function sdWatchChatRead(element, controller, list) {
    sdStopWatchingChatRead(element);
    if (!list || !list.length || !element.comments || typeof IntersectionObserver === "undefined") return;
    const unread = new Map();
    list.forEach(function (comment, index) {
        if (comment.boardCommentUnreadNow) unread.set(String(comment.sdCommentId), { comment, index });
    });
    if (!unread.size) return;

    let sent = -1;
    const observer = new IntersectionObserver(function (entries) {
        if (element.chatReadObserver !== observer || document.hidden || !element.isConnected) return;
        // Одной отметки достаточно для всех показанных сообщений до этой строки.
        let latest;
        for (const entry of entries) {
            if (!entry.isIntersecting || !entry.intersectionRect.height || !entry.intersectionRect.width
                    || getComputedStyle(entry.target).visibility !== "visible") continue;
            const row = unread.get(entry.target.dataset.id);
            if (row && row.index > sent && (!latest || row.index > latest.index)) latest = row;
        }
        if (latest) {
            sent = latest.index;
            controller.changeProperty("readVisibleComment", latest.comment);
        }
    }, { threshold: [0, 0.01] });
    element.chatReadObserver = observer;
    element.chatReadVisibility = function () {
        observer.disconnect();
        if (document.hidden) return;
        for (const row of element.comments.children) {
            if (row.classList.contains("cmt") && unread.has(row.dataset.id)) observer.observe(row);
        }
    };
    document.addEventListener("visibilitychange", element.chatReadVisibility);
    element.chatReadVisibility();
}

function storeTaskBoardChatComments() {
    const comments = sdTaskComments();

    function chatController(controller) {
        const adapted = Object.create(controller);
        adapted.changeProperty = function (property, object) {
            return controller.changeProperty(
                property === "removeBoardComment" ? "removeChatComment" : property,
                object
            );
        };
        return adapted;
    }

    return {
        render: function (element, controller) {
            element.chatNeedsInitialScroll = true;
            return comments.render(element, chatController(controller));
        },
        update: function (element, controller, list, options) {
            const result = comments.update(element, chatController(controller), list, options);
            sdInsertChatUnreadDivider(element, list);
            sdScrollChatOnOpen(element, list, true);
            sdWatchChatRead(element, controller, list);
            return result;
        },
        clear: function (element) {
            sdStopWatchingChatRead(element);
            return comments.clear(element);
        }
    };
}

function storeTaskBoardCardComments() {
    const comments = sdTaskComments();

    return {
        render: function (element, controller) {
            element.chatNeedsInitialScroll = true;
            return comments.render(element, controller);
        },
        update: function (element, controller, list, options) {
            // Проверяем положение до перестроения ленты. При чтении истории
            // не прокручиваем карточку и не отмечаем новые строки прочитанными.
            const atBottom = element.scrollHeight - element.scrollTop - element.clientHeight <= 32;
            const result = comments.update(element, controller, list, options);
            sdScrollChatOnOpen(element, list, atBottom);
            sdWatchChatRead(element, controller, list);
            return result;
        },
        clear: function (element) {
            sdStopWatchingChatRead(element);
            return comments.clear(element);
        }
    };
}

function storeTaskBoardChatList() {
    function findTask(list, id) {
        for (var i = 0; i < list.length; i++) {
            if (String(list[i].chatTaskId) === String(id)) return list[i];
        }
        return null;
    }

    function formatLastMessageDate(raw, isToday) {
        if (!raw) return "";
        var date = new Date(raw);
        if (isNaN(date.getTime())) return raw;
        var pad = function (value) { return (value < 10 ? "0" : "") + value; };
        if (isToday) return pad(date.getHours()) + ":" + pad(date.getMinutes());
        return pad(date.getDate()) + "." + pad(date.getMonth() + 1) + "." + date.getFullYear();
    }

    function ensureReadAllButton(element) {
        var listView = element.closest && element.closest(".sd-chat-list-view");
        if (!listView || listView.querySelector(".sd-chat-read-all")) return;

        var actions = document.createElement("div");
        actions.className = "sd-chat-list-actions";
        var button = document.createElement("button");
        button.type = "button";
        button.className = "sd-chat-read-all";
        button.textContent = "Прочитать все";
        button.addEventListener("click", function (event) {
            event.preventDefault();
            event.stopPropagation();
            if (element.sdController)
                element.sdController.changeProperty("markAllBoardChatsRead");
        });
        actions.appendChild(button);
        listView.insertBefore(actions, listView.firstChild);
    }

    return {
        render: function (element) {
            element.classList.add("sd-chat-task-list");
            ensureReadAllButton(element);
            element.addEventListener("dblclick", function (event) {
                var rowElement = event.target.closest && event.target.closest(".sd-chat-task-row");
                if (!rowElement || !element.contains(rowElement) || !element.sdController || !element.sdList)
                    return;

                event.preventDefault();
                event.stopPropagation();
                var task = findTask(element.sdList, rowElement.getAttribute("data-id"));
                if (task) element.sdController.changeProperty("openTaskChat", task);
            });
        },
        update: function (element, controller, list) {
            var scrollTop = element.scrollTop;
            element.sdController = controller;
            ensureReadAllButton(element);
            element.sdList = list || [];
            element.innerHTML = "";

            if (!list || !list.length) {
                var empty = document.createElement("div");
                empty.className = "sd-chat-task-list-empty";
                empty.textContent = "Нет переписок";
                element.appendChild(empty);
                return;
            }

            list.forEach(function (task) {
                var row = document.createElement("div");
                row.className = "sd-chat-task-row";
                row.setAttribute("data-id", task.chatTaskId);
                row.title = "Двойной щелчок — открыть переписку";

                var summary = document.createElement("div");
                summary.className = "sd-chat-task-row-summary";
                summary.innerHTML = task.chatTaskSummary || "";
                row.appendChild(summary);

                var meta = document.createElement("div");
                meta.className = "sd-chat-task-row-meta";
                var lastMessageDate = formatLastMessageDate(
                    task.chatLastCommentDateTime, task.chatLastCommentToday
                );
                if (lastMessageDate) {
                    var time = document.createElement("span");
                    time.className = "sd-chat-task-time";
                    time.textContent = lastMessageDate;
                    meta.appendChild(time);
                }

                var badges = document.createElement("div");
                badges.className = "sd-chat-task-row-badges";
                if (task.chatUnreadBadge) {
                    var unread = document.createElement("span");
                    unread.innerHTML = task.chatUnreadBadge;
                    badges.appendChild(unread);
                }
                if (task.chatMentionBadge) {
                    var mention = document.createElement("span");
                    mention.innerHTML = task.chatMentionBadge;
                    badges.appendChild(mention);
                }
                if (lastMessageDate || badges.childNodes.length) {
                    meta.appendChild(badges);
                    row.appendChild(meta);
                }
                element.appendChild(row);
            });

            element.scrollTop = scrollTop;
        },
        clear: function (element) {
            element.innerHTML = "";
            element.sdController = null;
            element.sdList = null;
        }
    };
}
