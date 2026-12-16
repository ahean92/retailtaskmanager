// Загрузка файлов на вкладке «Файлы» карточки задачи (board/TaskBoardFiles.lsf, CUSTOM 'sdInputFiles').
// Как платформенный inputFile (web/property/change/input/input-file.js), но с видимой зоной:
// кнопка «+ Файлы» (в панели кнопок списка, рядом с «Просмотр») — множественный выбор; перетаскивание и вставка (Ctrl+V) — на всю
// вкладку (контейнер .sd-files). Каждый файл уходит на сервер отдельным
// controller.change({name, extension, data: base64}) — сервер разбирает его IMPORT JSON.
function sdInputFiles() {
    function sendFiles(files, controller) {
        var list = Array.prototype.slice.call(files || []);
        function readFile(index) {
            if (index >= list.length) return;
            var file = list[index];
            var reader = new FileReader();
            reader.onload = function (e) {
                var encoded = e.target.result.toString().replace(/^data:(.*,)?/, '');
                if ((encoded.length % 4) > 0) encoded += '='.repeat(4 - (encoded.length % 4));
                var dot = file.name.lastIndexOf('.');
                controller.change({
                    name: dot === -1 ? file.name : file.name.substring(0, dot),
                    extension: dot === -1 ? '' : file.name.substring(dot + 1),
                    data: encoded
                });
                readFile(index + 1);
            };
            reader.readAsDataURL(file);
        }
        readFile(0);
    }

    function filesOf(items) {
        var files = [];
        for (var i = 0; items && i < items.length; i++)
            if (items[i].kind === 'file') files.push(items[i].getAsFile());
        return files;
    }

    return {
        render: function (element) {
            var zone = document.createElement('div');
            zone.className = 'sd-files-zone';

            var input = document.createElement('input');
            input.type = 'file';
            input.multiple = true;
            input.style.display = 'none';

            var button = document.createElement('button');
            button.type = 'button';
            button.className = 'btn btn-primary btn-sm';
            button.textContent = '+ Файлы';
            button.onclick = function () { if (!element.sdReadonly) input.click(); };

            button.title = 'Можно выбрать несколько файлов или перетащить их на вкладку';

            zone.appendChild(input);
            zone.appendChild(button);
            element.appendChild(zone);

            element.sdZone = zone;
            element.sdInput = input;
            element.sdButton = button;
        },
        update: function (element, controller, value) {
            var readonly = typeof controller.isReadOnly === 'function' && controller.isReadOnly();
            element.sdReadonly = readonly;
            element.sdButton.disabled = !!readonly;
            element.sdZone.classList.toggle('sd-files-readonly', !!readonly);

            element.sdInput.onchange = function () {
                sendFiles(element.sdInput.files, controller);
                element.sdInput.value = '';
            };

            // перетаскивать можно на всю вкладку, не только на полоску с кнопкой
            var area = (element.closest && element.closest('.sd-files')) || element.sdZone;
            area.ondragover = function (event) {
                if (element.sdReadonly) return;
                event.preventDefault();
                area.classList.add('sd-files-over');
            };
            area.ondragleave = function (event) {
                if (!area.contains(event.relatedTarget)) area.classList.remove('sd-files-over');
            };
            area.ondrop = function (event) {
                area.classList.remove('sd-files-over');
                if (element.sdReadonly) return;
                if (event.dataTransfer && event.dataTransfer.files.length > 0) {
                    event.preventDefault();
                    sendFiles(event.dataTransfer.files, controller);
                }
            };
            area.onpaste = function (event) {
                if (element.sdReadonly) return;
                var files = filesOf((event.clipboardData || {}).items);
                if (files.length > 0) {
                    event.stopPropagation();
                    sendFiles(files, controller);
                }
            };
        },
        clear: function (element) {
            var area = (element.closest && element.closest('.sd-files')) || element.sdZone;
            if (area) area.ondragover = area.ondragleave = area.ondrop = area.onpaste = null;
        }
    };
}
