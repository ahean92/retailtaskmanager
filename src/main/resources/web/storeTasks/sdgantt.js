function sdGantt() {
    var modePadding = { Day: "1m", Week: "6m", Month: "1y", Year: "2y" };

    class BoardGantt extends Gantt {
        yearColumnWidth() {
            return Math.max(this.config.view_mode.column_width, this.$container.clientWidth / this.dates.length);
        }

        setup_gantt_dates(keepDates) {
            super.setup_gantt_dates(keepDates);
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
            var mode = this.config.view_mode;
            if (mode.name === "Year")
                super.update_view_scale(Object.assign({}, mode, { column_width: this.yearColumnWidth() }));
        }

        change_view_mode(mode) {
            super.change_view_mode(mode);
        }

        todayPosition() {
            var marker = this.$current_highlight;
            return marker && marker.parentNode === this.$container ? marker.offsetLeft : null;
        }

        scroll_current() {
            var width = this.$container.clientWidth;
            this.pendingToday = !width;
            if (!width) return;
            var today = this.todayPosition();
            if (today !== null)
                this.$container.scrollLeft = today - width / 2;
            else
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
                t.dependencies = (t.dependencies ? String(t.dependencies).split(",") : [])
                    .filter(function (d) { return ids[d.trim()]; })
                    .map(function (d) { return d.trim(); })
                    .join(",");
                t.custom_class = "sd-gantt-" + (t.state || "open");
                t.name = String(t.name).replace(/^ +/, function (s) { return "\u00a0".repeat(s.length); });
            });

            if (!element.gantt) {
                var opts = Object.assign({}, options || {});
                opts.scroll_to = "today";
                opts.readonly_progress = true;
                opts.infinite_padding = false;
                opts.view_modes = Object.values(Gantt.VIEW_MODE).map(function (mode) {
                    return Object.assign({}, mode, { padding: modePadding[mode.name] || mode.padding });
                });
                opts.popup_on = "click";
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
                    element.sdResizeObserver = new ResizeObserver(function () {
                        clearTimeout(element.sdResizeTimer);
                        var gantt = element.gantt;
                        if (!gantt || !gantt.$container.clientWidth) return;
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
                var keepPosition = element.gantt.tasks.some(function (t) { return ids[String(t.id)]; });
                var previousToday = keepPosition ? element.gantt.todayPosition() : null;
                if (!keepPosition) scroll.scrollTop = 0;
                element.gantt.refresh(list);
                if (keepPosition) {
                    var currentToday = element.gantt.todayPosition();
                    if (previousToday !== null && currentToday !== null) left += currentToday - previousToday;
                    scroll.scrollTop = top;
                    scroll.scrollLeft = left;
                }
            }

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
            element.gantt.options.popup = function (ctx) {
                controller.changeObject(ctx.task, false);
                return false;
            };
        }
    };
}
