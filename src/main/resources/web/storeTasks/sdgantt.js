// Гант Service Desk (board/TaskBoardPlanning.lsf, форма boardGantt). Библиотека — Frappe Gantt из
// поставки платформы (модуль FrappeGantt), обёртка своя вместо платформенной frappeGantt():
//  - срок задачи — дата (DATE): Frappe отдаёт конец полосы как 23:59:59 последнего дня, и
//    платформенная обёртка, прибавляя секунду, сдвигала бы срок на следующий день;
//  - двойной щелчок по полосе открывает карточку задачи (действие edit формы);
//  - стрелка связи рисуется, только если предшественник тоже на диаграмме (иначе Frappe падает
//    на несуществующей полосе);
//  - пустой список очищает диаграмму, а не оставляет прежние полосы.
function sdGantt() {
    // Запас с каждой стороны от дат задач. У часовых режимов остаются настройки Frappe.
    var modePadding = { Day: "1m", Week: "6m", Month: "1y", Year: "2y" };

    class BoardGantt extends Gantt {
        yearColumnWidth() {
            // Считаем и запасные годы по краям. На длинной шкале сохраняем прокрутку.
            return Math.max(this.config.view_mode.column_width, this.$container.clientWidth / this.dates.length);
        }

        setup_gantt_dates(keepDates) {
            super.setup_gantt_dates(keepDates);
            // При открытии в режиме «Неделя» показываем сегодня даже на старых и будущих проектах.
            if (this.config.view_mode.name !== "Week") return;
            var today = new Date();
            today.setHours(0, 0, 0, 0);
            var from = new Date(today), to = new Date(today);
            from.setDate(from.getDate() - 6 * 7);
            to.setDate(to.getDate() + 6 * 7);
            if (from < this.gantt_start) this.gantt_start = from;
            if (to > this.gantt_end) this.gantt_end = to;
        }

        setup_dates(keepDates) {
            super.setup_dates(keepDates);
            // Число столбцов известно только после setup_dates. Ширина нужна и SVG, и заголовку.
            var mode = this.config.view_mode;
            if (mode.name === "Year")
                super.update_view_scale(Object.assign({}, mode, { column_width: this.yearColumnWidth() }));
        }

        change_view_mode(mode) {
            // Штатный список Frappe передаёт вторым аргументом true и оставляет границы
            // прежнего масштаба. Пересчитываем их при каждом выборе интервала.
            super.change_view_mode(mode);
        }

        todayPosition() {
            var marker = this.$current_highlight;
            return marker && marker.parentNode === this.$container ? marker.offsetLeft : null;
        }

        scroll_current() {
            // При первом refresh() плавная прокрутка Frappe может ещё стоять на левом краю.
            // Сразу ставим линию «Сегодня» по центру, как при нажатии кнопки.
            var width = this.$container.clientWidth;
            this.pendingToday = !width;
            if (!width) return;
            var today = this.todayPosition();
            if (today !== null)
                this.$container.scrollLeft = today - width / 2;
            else
                // На мелких интервалах сегодня может оказаться за пределами шкалы.
                super.set_scroll_position(this.get_oldest_starting_date());
        }
    }

    var modeLabels = {
        "Mode": "Интервал",
        "Hour": "Час",
        "Quarter Day": "Четверть дня",
        "Half Day": "Полдня",
        "Day": "День",
        "Week": "Неделя",
        "Month": "Месяц",
        "Year": "Год"
    };

    function localizeToolbar(element) {
        var today = element.querySelector(".side-header .today-button");
        if (today) today.textContent = "Сегодня";

        var select = element.querySelector(".side-header .viewmode-select");
        if (!select) return;
        select.setAttribute("aria-label", "Масштаб диаграммы");
        // Frappe ищет интервал по исходному value, переводим только подпись.
        Array.prototype.forEach.call(select.options, function (option) {
            if (modeLabels[option.value]) option.textContent = modeLabels[option.value];
        });
    }

    function findRow(list, id) {
        for (var i = 0; i < list.length; i++)
            if (String(list[i].id) === String(id)) return list[i];
        return null;
    }
    return {
        render: function (element) {
            element.classList.add("sd-gantt");
            element.addEventListener("dblclick", function (e) {
                var bar = e.target.closest && e.target.closest(".bar-wrapper");
                if (!bar || !element.sdController || !element.sdList) return;
                var row = findRow(element.sdList, bar.getAttribute("data-id"));
                if (row) element.sdController.changeProperty("edit", row);
            });
        },
        update: function (element, controller, list, options) {
            element.sdController = controller;
            element.sdList = list;

            if (list.length === 0) {
                if (element.gantt) {
                    if (element.sdResizeObserver) {
                        element.sdResizeObserver.disconnect();
                        element.sdResizeObserver = null;
                    }
                    clearTimeout(element.sdResizeTimer);
                    element.gantt = null;
                    element.innerHTML = "";
                }
                element.classList.add("sd-gantt-empty");
                return;
            }
            element.classList.remove("sd-gantt-empty");

            var ids = {};
            list.forEach(function (t) { ids[String(t.id)] = true; });
            list.forEach(function (t) {
                // связи задач (TaskBoardLinks): id предшественников через запятую; оставляем только
                // тех, кто сам на диаграмме
                t.dependencies = (t.dependencies ? String(t.dependencies).split(",") : [])
                    .filter(function (d) { return ids[d.trim()]; })
                    .map(function (d) { return d.trim(); })
                    .join(",");
                // state: open | overdue | closed, у вехи суффикс -milestone; Frappe берёт custom_class одним классом (без пробелов)
                t.custom_class = "sd-gantt-" + (t.state || "open");
                // ведущие пробелы (отступ подзадачи) — неразрывные, иначе SVG схлопнет их
                t.name = String(t.name).replace(/^ +/, function (s) { return "\u00a0".repeat(s.length); });
            });

            if (!element.gantt) {
                var opts = Object.assign({}, options || {});
                opts.scroll_to = "today";
                opts.readonly_progress = true;
                opts.infinite_padding = false;
                // Frappe меняет padding при построении шкалы. Общие режимы библиотеки не трогаем.
                opts.view_modes = Object.values(Gantt.VIEW_MODE).map(function (mode) {
                    return Object.assign({}, mode, { padding: modePadding[mode.name] || mode.padding });
                });
                opts.popup_on = "click";
                // Frappe создаёт панель заново при открытии, смене масштаба и refresh().
                opts.on_view_change = function () {
                    localizeToolbar(element);
                    element.sdList.forEach(function (t) {
                        if (element.sdController.isCurrent(t)) {
                            var bar = element.querySelector(".bar-wrapper[data-id='" + t.id + "']");
                            if (bar) bar.classList.add("current");
                        }
                    });
                };
                element.gantt = new BoardGantt(element, list, opts);
                if (typeof ResizeObserver !== "undefined") {
                    // При перетягивании границы формы перерисовываем шкалу после паузы.
                    element.sdResizeObserver = new ResizeObserver(function () {
                        clearTimeout(element.sdResizeTimer);
                        var gantt = element.gantt;
                        if (!gantt || !gantt.$container.clientWidth) return;
                        // Скрытая при загрузке вкладка получила ширину.
                        if (gantt.pendingToday) gantt.scroll_current();
                        if (gantt.options.view_mode !== "Year") return;
                        element.sdResizeTimer = setTimeout(function () {
                            var chart = element.gantt;
                            if (chart && chart.options.view_mode === "Year" && chart.$container.clientWidth &&
                                chart.yearColumnWidth() !== chart.config.column_width)
                                chart.change_view_mode();
                        }, 100);
                    });
                    element.sdResizeObserver.observe(element.gantt.$container);
                }
            } else {
                var scroll = element.gantt.$container;
                var top = scroll.scrollTop, left = scroll.scrollLeft;
                // При переходе на другой проект прежняя позиция может попасть в пустую часть шкалы.
                var keepPosition = element.gantt.tasks.some(function (t) { return ids[String(t.id)]; });
                var previousToday = keepPosition ? element.gantt.todayPosition() : null;
                if (!keepPosition) scroll.scrollTop = 0;
                element.gantt.refresh(list);
                if (keepPosition) {
                    // При изменении начала шкалы сохраняем видимый период относительно линии «Сегодня».
                    var currentToday = element.gantt.todayPosition();
                    if (previousToday !== null && currentToday !== null) left += currentToday - previousToday;
                    scroll.scrollTop = top;
                    scroll.scrollLeft = left;
                }
            }

            // перетаскивание полосы: начало и срок — датами (часы отбрасываются сервером: свойства формы DATE).
            // Frappe шлёт date_change на каждую сдвинутую полосу (с зависимыми — несколько) подряд при
            // отпускании мыши; собираем их в один запрос, иначе каждый ответ перерисовывал бы диаграмму
            // и гасил полосы, которые ещё не сохранены
            element.gantt.options.on_date_change = function (task, start, end) {
                var batch = element.sdDateBatch;
                if (!batch) {
                    batch = element.sdDateBatch = { properties: [], objects: [], values: [] };
                    setTimeout(function () {
                        var b = element.sdDateBatch;
                        element.sdDateBatch = null;
                        if (b && b.objects.length)
                            element.sdController.changeProperties(b.properties, b.objects, b.values, true);
                    }, 0);
                }
                batch.properties.push("start", "end");
                batch.objects.push(task, task);
                batch.values.push(start, end);
            };
            // щелчок — сделать задачу текущей; всплывающую подсказку Frappe не показывать
            element.gantt.options.popup = function (ctx) {
                controller.changeObject(ctx.task, false);
                return false;
            };
        }
    };
}
