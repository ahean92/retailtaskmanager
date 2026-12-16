function storeTaskBoard() {
    function same(a, b) { return a != null && b != null && String(a) === String(b); }
    return sdKanban({
        key: "task",
        header: function (t) { return sdKanbanHeader(t.nameType, t.nameObject); },
        subtitle: function (t) { return t.boardName ? t.boardName + " · " + (t.nameAuthor || "") : t.nameAuthor; },
        text: function (t) { return t.name; },
        status: function (t) { return t.nameStatus; },
        priority: function (t) { return t.namePriority; },
        created: function (t) { return t.start; },
        due: function (t) { return t.deadline; },
        assignee: function (t) { return t.nameAssignedTo || t.nameAssigneeTeam; },
        pinnedMessagesUrl: function (t) { return t.pinnedMessagesUrl; },
        badge: function (t) { return t.authoredOutsideTeam ? "Создана мной" : null; },
        muted: function (t) { return !!t.authoredOutsideTeam; },
        watcherOnly: function (t) { return !!t.watcherOnly; },
        subtasks: function (t) {
            return t.countSubtasks ? { done: t.closedSubtasks || 0, total: t.countSubtasks } : null;
        },
        parent: function (t) { return t.nameParentTask; },
        id: function (t) { return t.taskKey; },
        parentKey: function (t) { return t.parentKey; },
        waiting: function (t) { return t.waitingFor; },
        assigneeChoicesUrl: function (t) { return t.assigneeChoicesUrl; },
        lane: function (t) { return { key: t.assigneeKey || "", name: t.nameAssignedTo || t.nameAssigneeTeam || "Без исполнителя" }; },
        laneStats: function (t) {
            if (!t.assigneeKey) return null;
            return {
                open: t.summaryLaneOpen || t.laneOpen || 0,
                overdue: t.summaryLaneOverdue || t.laneOverdue || 0,
                over: !!(t.summaryLaneOver || t.laneOver)
            };
        },
        canReorder: function (t) {
            return !t.observerOnly || (Array.isArray(t.boardObserverAuthorDecisionStatuses)
                && t.boardObserverAuthorDecisionStatuses.length > 0);
        },
        prepareDrop: function (t) {
            if (t.observerOnly) {
                if (!t.boardObserverAuthorCanDecide
                        || Array.isArray(t.boardObserverAuthorDecisionStatuses)
                        || t.boardObserverAuthorDecisionStatusesLoading) return;
                if (!t.boardObserverAuthorDecisionStatusesUrl) {
                    console.error("Не задан URL для загрузки допустимых статусов приёмки");
                    return;
                }
                t.boardObserverAuthorDecisionStatusesLoading = true;
                fetch(t.boardObserverAuthorDecisionStatusesUrl, { credentials: "same-origin" })
                    .then(function (response) {
                        return response.json().then(function (data) {
                            if (!response.ok)
                                throw new Error(data && data.message || "Не удалось загрузить допустимые статусы приёмки");
                            if (!Array.isArray(data))
                                throw new Error("Сервер вернул некорректный список статусов приёмки");
                            return data;
                        });
                    })
                    .then(function (statuses) { t.boardObserverAuthorDecisionStatuses = statuses; })
                    .catch(function (error) {
                        console.error("Не удалось загрузить допустимые статусы приёмки", error);
                    })
                    .then(function () { t.boardObserverAuthorDecisionStatusesLoading = false; });
                return;
            }
            if (Array.isArray(t.nextStatuses) || t.nextStatusesLoading) return;
            if (!t.nextStatusesUrl) {
                console.error("Не задан URL для загрузки допустимых статусов задачи");
                return;
            }
            t.nextStatusesLoading = true;
            fetch(t.nextStatusesUrl, { credentials: "same-origin" })
                .then(function (response) {
                    return response.json().then(function (data) {
                        if (!response.ok)
                            throw new Error(data && data.message || "Не удалось загрузить допустимые статусы задачи");
                        if (!Array.isArray(data))
                            throw new Error("Сервер вернул некорректный список допустимых статусов");
                        return data;
                    });
                })
                .then(function (statuses) { t.nextStatuses = statuses; })
                .catch(function (error) {
                    console.error("Не удалось загрузить допустимые статусы задачи", error);
                })
                .then(function () { t.nextStatusesLoading = false; });
        },
        canDrop: function (t, columnId, column) {
            if (t.observerOnly) {
                if (!column || same(column.statusId, t.currentStatus)) return false;
                return Array.isArray(t.boardObserverAuthorDecisionStatuses)
                    && t.boardObserverAuthorDecisionStatuses.some(function (s) {
                        return same(s.id, column.statusId);
                    });
            }
            if (!column || same(column.statusId, t.currentStatus)) return true;
            return Array.isArray(t.nextStatuses)
                && t.nextStatuses.some(function (s) { return same(s.id, column.statusId); });
        },
        createStatus: "createIn",
        archived: function (t) { return !!t.archived; },
        archive: "archive",
        unarchive: "unarchive",
        canArchive: function (t) { return !t.observerOnly; },
        canAssign: function (t) { return !!t.boardCanAssign; },
        canClose: function (t) { return !!t.closeOnBoard; },
        canDelete: function (t) { return !!t.deleteOnBoard; }
    });
}
