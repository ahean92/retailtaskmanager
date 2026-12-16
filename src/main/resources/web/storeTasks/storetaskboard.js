// Доска Service Desk (board/TaskBoardView.lsf, форма boardKanban). Компонент — sdkanban.js, копия доски
// списка задач (storetaskkanban.js); отличаются колонки: это колонки выбранной доски, у каждой
// свой статус (column.statusId), и колонок одного статуса может быть несколько.
function storeTaskBoard() {
    function same(a, b) { return a != null && b != null && String(a) === String(b); }
    return sdKanban({
        key: "task",
        header: function (t) { return sdKanbanHeader(t.nameType, t.nameObject); },
        // «Проект / доска» пуст (все проекты) — на карточке ещё и её проект/доска (boardName)
        subtitle: function (t) { return t.boardName ? t.boardName + " · " + (t.nameAuthor || "") : t.nameAuthor; },
        text: function (t) { return t.name; },
        status: function (t) { return t.nameStatus; },
        priority: function (t) { return t.namePriority; },
        created: function (t) { return t.start; },
        due: function (t) { return t.deadline; },
        assignee: function (t) { return t.nameAssignedTo || t.nameAssigneeTeam; },
        pinnedMessagesUrl: function (t) { return t.pinnedMessagesUrl; },
        // задача, которую создал сам сотрудник, но назначил не своей команде: бейдж и приглушение карточки
        badge: function (t) { return t.authoredOutsideTeam ? "Создана мной" : null; },
        muted: function (t) { return !!t.authoredOutsideTeam; },
        watcherOnly: function (t) { return !!t.watcherOnly; },
        // подзадачи, как в YouGile: у родительской — значок со счётчиком «закрыто / всего»,
        // у подзадачи — строка с родительской задачей (TaskBoardDetails)
        subtasks: function (t) {
            return t.countSubtasks ? { done: t.closedSubtasks || 0, total: t.countSubtasks } : null;
        },
        parent: function (t) { return t.nameParentTask; },
        // ключ задачи — по нему карточка является родителем подзадач (sdkanban.js, подсветка при наведении)
        id: function (t) { return t.taskKey; },
        // ключ родительской задачи — по нему карточки подзадач подсвечиваются при наведении (sdkanban.js)
        parentKey: function (t) { return t.parentKey; },
        // связь задач не даёт начать (TaskBoardLinks): «ждёт #41, #45»
        waiting: function (t) { return t.waitingFor; },
        // Список исполнителей запрашивается только при открытии попапа назначения
        // (TaskBoardView.boardAssigneeChoicesApi).
        assigneeChoicesUrl: function (t) { return t.assigneeChoicesUrl; },
        // дорожка — исполнитель (включается галочкой «По исполнителю» над доской)
        lane: function (t) { return { key: t.assigneeKey || "", name: t.nameAssignedTo || t.nameAssigneeTeam || "Без исполнителя" }; },
        // нагрузка исполнителя в заголовке дорожки — те же цифры, что в полосе над доской
        // SHOWIF оставляет на форме один набор полей в зависимости от прав и метки.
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
        // перенос в колонку того же статуса — только место на доске, правила статусов его не
        // касаются; в колонку другого статуса — если правила смены статуса (nextStatuses,
        // StoreTaskWorkflow) пускают задачу в статус этой колонки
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
            // Автор-наблюдатель с правом решения может перетащить задачу только на «В работу»
            // (вернуть) или «Выполнено» (принять), и только пока задача на приёмке.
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
        // «+» в колонке: id колонки пишется в createIn (TaskBoardView), сервер создаёт задачу
        createStatus: "createIn",
        // архив (TaskBoardArchive): архивные карточки — разделом «Архив» внизу колонки; «В архив» /
        // «Вернуть из архива» во всплывающем окне карточки; наблюдателю нельзя
        archived: function (t) { return !!t.archived; },
        archive: "archive",
        unarchive: "unarchive",
        canArchive: function (t) { return !t.observerOnly; },
        // менять исполнителя в окне карточки вправе не всякий с правом «Назначать исполнителя»,
        // а тот, кому разрешает правило досков (TaskBoardAccess.boardCanAssign)
        canAssign: function (t) { return !!t.boardCanAssign; },
        canClose: function (t) { return !!t.closeOnBoard; },
        canDelete: function (t) { return !!t.deleteOnBoard; }
    });
}
