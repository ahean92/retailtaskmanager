// Шаг стрелок дерева — 16 px. Корень «Все» остаётся в штатной ячейке без отступа.
function sdBoardServiceTreeLabel(level) {
    return {
        render(element) {
            const label = document.createElement('span');
            label.style.marginInlineStart = (16 * level) + 'px';
            element.appendChild(label);
            element.sdTreeLabel = label;
        },
        update(element, controller, value) {
            element.sdTreeLabel.textContent = value || '';
        },
        clear(element) {
            element.sdTreeLabel.remove();
            delete element.sdTreeLabel;
        }
    };
}

function sdBoardServiceCategoryName() {
    return sdBoardServiceTreeLabel(1);
}

function sdBoardServiceTreeName() {
    return sdBoardServiceTreeLabel(2);
}

function sdBoardServiceFilterTags() {
    const splitNames = text => {
        const names = new Map();
        for (const line of (text || '').split('\n')) {
            const name = line.replace(/\s+/g, ' ').trim();
            const key = name.toLowerCase();
            if (name && !names.has(key)) names.set(key, name);
        }
        return Array.from(names.values());
    };
    const same = (left, right) => left.toLowerCase() === right.toLowerCase();

    const closeDropdown = element => {
        if (element.dropdown) {
            element.dropdown.remove();
            element.dropdown = null;
        }
        element.items = [];
        element.active = -1;
    };

    const commit = (element, names) => {
        clearTimeout(element.timer);
        closeDropdown(element);
        element.suggestions = [];
        element.input.value = '';
        element.controller.change(names.length ? names.join('\n') : null);
    };

    const select = (element, name) => {
        if (!element.names.some(selected => same(selected, name)))
            commit(element, element.names.concat(name));
    };

    const highlight = (element, index) => {
        element.active = index;
        if (!element.dropdown) return;
        Array.from(element.dropdown.children).forEach((item, i) => {
            item.classList.toggle('sd-service-filter-item-active', i === index);
            if (i === index) item.scrollIntoView({ block: 'nearest' });
        });
    };

    const showDropdown = (element, items) => {
        closeDropdown(element);
        if (!items.length || document.activeElement !== element.input) return;

        const dropdown = document.createElement('div');
        dropdown.classList.add('sd-service-filter-dropdown');
        items.forEach((name, i) => {
            const item = document.createElement('div');
            item.classList.add('sd-service-filter-item');
            item.textContent = name;
            item.onmousedown = event => {
                event.preventDefault();
                event.stopPropagation();
            };
            item.onclick = event => {
                event.preventDefault();
                event.stopPropagation();
                select(element, name);
            };
            item.onmouseenter = () => highlight(element, i);
            dropdown.appendChild(item);
        });

        const rect = element.box.getBoundingClientRect();
        dropdown.style.left = rect.left + 'px';
        dropdown.style.minWidth = rect.width + 'px';
        document.body.appendChild(dropdown);

        const above = rect.top;
        const below = window.innerHeight - rect.bottom;
        const height = dropdown.offsetHeight;
        const openUp = height > below && above > below;
        const available = openUp ? above : below;
        if (height > available)
            dropdown.style.maxHeight = Math.max(0, available - 4) + 'px';
        if (openUp)
            dropdown.style.bottom = (window.innerHeight - rect.top) + 'px';
        else
            dropdown.style.top = rect.bottom + 'px';

        element.dropdown = dropdown;
        element.items = items;
        element.active = -1;
    };

    const requestSuggestions = element => {
        clearTimeout(element.timer);
        element.timer = setTimeout(() => {
            element.controller.change('?' + element.input.value.trim());
        }, 250);
    };

    const onKeyDown = (element, event) => {
        event.stopPropagation();
        switch (event.key) {
            case 'ArrowDown':
            case 'ArrowUp':
                if (element.items.length) {
                    event.preventDefault();
                    const count = element.items.length;
                    const step = event.key === 'ArrowDown' ? 1 : -1;
                    const next = element.active < 0
                        ? (step > 0 ? 0 : count - 1)
                        : (element.active + step + count) % count;
                    highlight(element, next);
                }
                break;
            case 'Enter':
                if (element.active >= 0) {
                    event.preventDefault();
                    select(element, element.items[element.active]);
                }
                break;
            case 'Escape':
                if (element.dropdown) {
                    event.preventDefault();
                    closeDropdown(element);
                } else {
                    element.input.blur();
                }
                break;
            case 'Backspace':
                if (!element.input.value && element.names.length) {
                    event.preventDefault();
                    commit(element, element.names.slice(0, -1));
                }
                break;
        }
    };

    return {
        render: function (element) {
            const box = document.createElement('div');
            box.classList.add('sd-service-filter-tags');

            const input = document.createElement('input');
            input.classList.add('sd-service-filter-input');
            input.type = 'text';
            input.autocomplete = 'off';
            box.appendChild(input);

            element.box = box;
            element.input = input;
            element.names = [];
            element.suggestions = [];
            element.items = [];
            element.active = -1;
            element.appendChild(box);

            ['mousedown', 'click', 'dblclick'].forEach(type => box.addEventListener(type, event => {
                event.stopPropagation();
                if (type === 'mousedown' && event.target === box) {
                    event.preventDefault();
                    input.focus();
                }
                // Повторный клик в активном поле не вызывает событие focus.
                if (type === 'click' && document.activeElement === input && !element.dropdown) {
                    showDropdown(element, element.suggestions);
                    if (!element.dropdown) requestSuggestions(element);
                }
            }));
            ['keypress', 'keyup'].forEach(type => input.addEventListener(type, event => event.stopPropagation()));
            input.addEventListener('keydown', event => onKeyDown(element, event));
            input.addEventListener('input', () => requestSuggestions(element));
            input.addEventListener('focus', () => {
                if (element.controller && element.controller.form
                        && element.controller.form.startEditing)
                    element.controller.form.startEditing(input);
                showDropdown(element, element.suggestions);
                requestSuggestions(element);
            });
            input.addEventListener('blur', () => {
                if (element.controller && element.controller.form
                        && element.controller.form.stopEditing)
                    element.controller.form.stopEditing(input);
                clearTimeout(element.timer);
                closeDropdown(element);
                input.value = '';
            });
        },
        update: function (element, controller, value) {
            element.controller = controller;
            if (value && value.startsWith('?')) return;

            element.box.style.display = '';
            const taskTypeMode = value && value.startsWith('T:');
            const objectMode = value && value.startsWith('O:');
            const codeMode = value && value.startsWith('C:');
            const addressMode = value && value.startsWith('A:');
            element.input.placeholder = codeMode
                ? 'Введите код объекта'
                : addressMode ? 'Введите адрес объекта'
                    : objectMode ? 'Введите название объекта'
                        : taskTypeMode ? 'Введите тип задачи' : 'Введите название услуги';
            const parts = (value || '').replace(/^[STOCA]:/, '').replace(/\r\n?/g, '\n').split('\n\n');
            element.names = splitNames(parts[0]);
            element.suggestions = splitNames(parts[1]);
            const editable = controller.isReadOnly() == null;
            element.input.style.display = editable ? '' : 'none';

            element.box.querySelectorAll('.sd-service-filter-tag').forEach(tag => tag.remove());
            element.names.forEach(name => {
                const tag = document.createElement('span');
                tag.classList.add('sd-service-filter-tag');
                tag.title = name;

                const label = document.createElement('span');
                label.classList.add('sd-service-filter-label');
                label.textContent = name;
                tag.appendChild(label);

                if (editable) {
                    const remove = document.createElement('span');
                    remove.classList.add('sd-service-filter-remove');
                    remove.textContent = '×';
                    remove.title = 'Убрать';
                    remove.onmousedown = event => {
                        event.stopPropagation();
                        event.preventDefault();
                    };
                    remove.onclick = event => {
                        event.stopPropagation();
                        event.preventDefault();
                        commit(element, element.names.filter(selected => !same(selected, name)));
                    };
                    tag.appendChild(remove);
                }
                element.box.insertBefore(tag, element.input);
            });

            showDropdown(element, element.suggestions);
        },
        clear: function (element) {
            clearTimeout(element.timer);
            closeDropdown(element);
        }
    };
}
