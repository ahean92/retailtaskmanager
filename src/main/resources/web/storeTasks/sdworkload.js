// Панель нагрузки слева от доски Service Desk (board/TaskBoardWorkload.lsf): два ряда.
//   sdWorkloadTeams — команды (CUSTOM 'sdWorkloadTeams'): teamWho, teamOpen, teamOverdue,
//     teamPeople (сотрудников), teamCap (порог команды), teamPicked; щелчок — действие teamPick
//     (доска и ряд сотрудников — только эта команда / снова все).
//   sdWorkload — сотрудники (CUSTOM 'sdWorkload'): who, open, overdue, picked; щелчок — pick
//     (фильтр доски по человеку / снять); teamName — выбранная команда (подпись ряда); inPicked —
//     сотрудник выбранной команды (при выбранной команде ряд оставляет только их). Полем строки, а не опцией: смена опции по щелчку валила веб-клиент 6.2.
// Опция limit — порог нагрузки человека. Аватар — sdKanbanAvatar из sdkanban.js.

// заполненность до порога: до 70% — спокойно, до порога — внимание, сверх — перегрузка
function sdWorkloadLevel(open, limit) {
    if (!limit) return "sd-wl-ok";
    if (open > limit) return "sd-wl-over";
    if (open >= limit * 0.7) return "sd-wl-warn";
    return "sd-wl-ok";
}

// f — имена полей строки и действия: who, open, overdue, picked, pick, team (ряд команд),
// people, cap
function sdWorkloadStrip(f) {
    function chipOf(item, limit, controller) {
        const who = item[f.who] || "";
        const open = item[f.open] || 0;
        const overdue = item[f.overdue] || 0;
        const picked = !!item[f.picked];
        const cap = f.cap ? (item[f.cap] || 0) : limit;
        const people = f.people ? (item[f.people] || 0) : 0;

        const chip = document.createElement("button");
        chip.type = "button";
        chip.className = "sd-wl-chip " + sdWorkloadLevel(open, cap) + (picked ? " sd-wl-picked" : "")
            + (f.team ? " sd-wl-team" : "");
        chip.title = who + ": в работе " + open + (cap ? " из " + cap : "")
            + (overdue ? ", просрочено " + overdue : "")
            + (f.team ? ", сотрудников " + people : "")
            + (picked ? " — щелчок снимет выбор" : (f.team ? " — щелчок покажет команду" : " — щелчок покажет только его задачи"));

        const avatar = document.createElement("span");
        avatar.className = "sd-wl-avatar";
        if (typeof sdKanbanAvatar === "function") sdKanbanAvatar(avatar, who);
        else avatar.textContent = who.charAt(0) || "?";
        if (f.team) avatar.innerHTML = "<i class=\"bi bi-people-fill\"></i>";
        chip.appendChild(avatar);

        const body = document.createElement("span");
        body.className = "sd-wl-body";
        const name = document.createElement("span");
        name.className = "sd-wl-name";
        name.textContent = who;
        body.appendChild(name);

        const nums = document.createElement("span");
        nums.className = "sd-wl-nums";
        nums.textContent = open + (cap ? " / " + cap : "") + (f.team ? " · " + people + " чел." : "");
        if (overdue) {
            const od = document.createElement("span");
            od.className = "sd-wl-overdue";
            od.textContent = "просрочено " + overdue;
            nums.appendChild(od);
        }
        body.appendChild(nums);

        const bar = document.createElement("span");
        bar.className = "sd-wl-bar";
        const fill = document.createElement("span");
        fill.style.width = (cap ? Math.min(100, Math.round(open * 100 / cap)) : (open ? 100 : 0)) + "%";
        bar.appendChild(fill);
        body.appendChild(bar);
        chip.appendChild(body);

        chip.addEventListener("click", function () { controller.changeProperty(f.pick, item); });
        return chip;
    }

    return {
        render: function (element) {
            const strip = document.createElement("div");
            strip.className = "sd-wl" + (f.team ? " sd-wl-teams" : "");
            element.appendChild(strip);
            // прокручивается сам strip (сверху вниз); у обёрток платформы прокрутку гасим,
            // чтобы не было второй полосы рядом с блоком
            element.style.overflowY = "hidden";
            // обёртка сжимается по высоте блока, иначе strip растягивается по содержимому и не прокручивается
            element.style.flex = "1 1 0px";
            element.style.minHeight = "0";
            if (element.parentElement) {
                element.parentElement.style.overflowY = "hidden";
                element.parentElement.style.minHeight = "0";
            }
            element.sdStrip = strip;
        },
        update: function (element, controller, list, options) {
            if (options) {
                element.sdLimit = options.limit || 0;

            }
            const limit = element.sdLimit || 0;
            const teamName = f.teamName && list && list.length ? (list[0][f.teamName] || "") : "";
            const strip = element.sdStrip;
            strip.innerHTML = "";

            const label = document.createElement("span");
            label.className = "sd-wl-label";
            label.textContent = f.team ? "Команды" : (teamName ? "Сотрудники: " + teamName : "Сотрудники");
            strip.appendChild(label);

            const items = (list || []).filter(function (item) {
                return !f.inPicked || !teamName || item[f.inPicked];
            });
            // загруженные — первыми, при равенстве — по просрочкам, затем по имени
            items.sort(function (a, b) {
                return (b[f.open] || 0) - (a[f.open] || 0) || (b[f.overdue] || 0) - (a[f.overdue] || 0)
                    || String(a[f.who] || "").localeCompare(String(b[f.who] || ""));
            });
            if (!items.length) {
                const empty = document.createElement("span");
                empty.className = "sd-wl-empty";
                empty.textContent = f.team ? "Команд с задачами нет" : "Нет сотрудников с открытыми задачами";
                strip.appendChild(empty);
                return;
            }
            for (const item of items) strip.appendChild(chipOf(item, limit, controller));
        },
        clear: function (element) {
            if (element.sdStrip) element.sdStrip.innerHTML = "";
        }
    };
}

function sdWorkloadTeams() {
    return sdWorkloadStrip({ team: true, who: "teamWho", open: "teamOpen", overdue: "teamOverdue",
        picked: "teamPicked", pick: "teamPick", people: "teamPeople", cap: "teamCap" });
}

function sdWorkload() {
    return sdWorkloadStrip({ who: "who", open: "open", overdue: "overdue", picked: "picked", pick: "pick",
        teamName: "teamName", inPicked: "inPicked" });
}

// У групп со сводками свои идентификаторы свойств формы. Отрисовка и клики общие.
function sdWorkloadSummaryTeams() {
    return sdWorkloadStrip({ team: true, who: "summaryTeamWho", open: "summaryTeamOpen",
        overdue: "summaryTeamOverdue", picked: "summaryTeamPicked", pick: "summaryTeamPick",
        people: "summaryTeamPeople", cap: "summaryTeamCap" });
}

function sdWorkloadSummary() {
    return sdWorkloadStrip({ who: "summaryWho", open: "summaryEmployeeOpen",
        overdue: "summaryEmployeeOverdue", picked: "summaryPicked", pick: "summaryPick",
        teamName: "summaryTeamName", inPicked: "summaryInPicked" });
}
