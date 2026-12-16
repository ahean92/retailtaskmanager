
function sdPlainText(html) {
    let d = document.createElement("div");
    d.innerHTML = html || "";
    return (d.textContent || "").replace(/\s+/g, " ").trim();
}

function sdTaskComments() {

    function hueOf(str) {
        let h = 0;
        str = str || "?";
        for (let i = 0; i < str.length; i++) h = (h * 31 + str.charCodeAt(i)) % 360;
        return h;
    }

    function initialsOf(str) {
        let parts = (str || "").trim().split(/\s+/).filter(Boolean);
        if (!parts.length) return "?";
        let s = parts[0][0] + (parts.length > 1 ? parts[parts.length - 1][0] : "");
        return s.toUpperCase();
    }

    function formatCommentDateTime(raw) {
        raw = raw || "";
        let d = new Date(raw);
        if (isNaN(d)) return raw;
        let p2 = function (n) { return (n < 10 ? "0" : "") + n; };
        return p2(d.getDate()) + "." + p2(d.getMonth() + 1) + "." + d.getFullYear() +
            " " + p2(d.getHours()) + ":" + p2(d.getMinutes());
    }

    function iconButton(cls, icon, title, onClick) {
        let btn = document.createElement("button");
        btn.type = "button";
        btn.className = "cmt-btn " + cls;
        btn.title = title;
        let i = document.createElement("i");
        i.className = icon;
        btn.appendChild(i);
        btn.addEventListener("click", onClick);
        return btn;
    }

    function boardCommentActionBlocked() {
        var editor = document.querySelector('.comment-editor-field');
        if (!editor) return false;
        var message = editor.uploadingFiles
            ? 'Дождитесь окончания загрузки файлов.'
            : editor.mode === 'edit' ? 'Сначала сохраните или отмените текущее редактирование.' : '';
        if (!message) return false;
        var status = editor.querySelector('.comment-editor-attachment-list') ||
            editor.querySelector('.comment-editor-attachment-name');
        if (status) {
            status.hidden = false;
            status.textContent = message;
        }
        return true;
    }

    function imageAttachmentToPreview(link) {
        var img = link.querySelector('img');
        var name = (img && (img.title || img.alt)) || '';
        while (link.firstChild) link.removeChild(link.firstChild);
        if (img) {
            img.removeAttribute('style');
            img.removeAttribute('width');
            img.removeAttribute('height');
            img.className = 'cmt-attachment-preview';
            img.alt = name || 'Изображение';
            link.appendChild(img);
        } else {
            var icon = document.createElement('i');
            icon.className = 'bi bi-image';
            link.appendChild(icon);
        }
        if (name) {
            var label = document.createElement('span');
            label.textContent = name;
            link.appendChild(label);
        }
        link.classList.remove('cmt-attachment-image');
        link.classList.add('cmt-attachment-file');
    }

    function renderPinnedMessages(element, list) {
        const strip = element.pinnedMessages;
        strip.innerHTML = "";
        const pinned = (list || []).filter(function (comment) {
            return comment.boardCommentPinned;
        });
        element.pinnedBar.hidden = !pinned.length;
        if (!pinned.length) return;

        pinned.forEach(function (comment, index) {
            const previewText = sdPlainText(comment.sdText) || "Вложение";
            const item = document.createElement("button");
            item.type = "button";
            item.className = "sd-pinned-message";
            item.dataset.id = comment.sdCommentId;
            item.title = "Перейти к закреплённому сообщению";

            const icon = document.createElement("i");
            icon.className = "bi bi-pin-angle-fill";
            item.appendChild(icon);

            const content = document.createElement("span");
            content.className = "sd-pinned-message-content";

            const label = document.createElement("span");
            label.className = "sd-pinned-message-label";
            label.textContent = "Закреплённое сообщение";
            content.appendChild(label);

            const preview = document.createElement("span");
            preview.className = "sd-pinned-message-preview";
            preview.textContent = previewText;
            content.appendChild(preview);
            item.appendChild(content);

            if (pinned.length > 1) {
                const position = document.createElement("span");
                position.className = "sd-pinned-message-position";
                position.textContent = (index + 1) + "/" + pinned.length;
                item.appendChild(position);
            }

            strip.appendChild(item);
        });
    }

    return {
        render: function (element, controller) {
            element.classList.add("comments-field");
            let pinnedBar = document.createElement("div");
            pinnedBar.className = "sd-pinned-bar";
            pinnedBar.hidden = true;
            let pinnedMessages = document.createElement("div");
            pinnedMessages.className = "sd-pinned-messages";
            pinnedBar.appendChild(pinnedMessages);
            pinnedBar.addEventListener("click", function (event) {
                let pinnedMessage = event.target.closest(".sd-pinned-message");
                if (!pinnedMessage) return;
                let target = element.comments.querySelector(
                    '.cmt[data-id="' + pinnedMessage.dataset.id + '"]'
                );
                if (!target) return;
                target.scrollIntoView({ behavior: "smooth", block: "center" });
                target.classList.add("cmt-flash");
                setTimeout(function () { target.classList.remove("cmt-flash"); }, 1600);
            });
            pinnedMessages.addEventListener("wheel", function (event) {
                if (pinnedMessages.scrollWidth <= pinnedMessages.clientWidth
                        || Math.abs(event.deltaY) <= Math.abs(event.deltaX)) return;
                pinnedMessages.scrollLeft += event.deltaY;
                event.preventDefault();
            }, { passive: false });
            element.appendChild(pinnedBar);
            let comments = document.createElement("div");
            comments.classList.add("comments");
            element.appendChild(comments);
            element.pinnedBar = pinnedBar;
            element.pinnedMessages = pinnedMessages;
            element.comments = comments;
            comments.addEventListener("click", function (e) {
                let quote = e.target.closest(".cmt-quote");
                if (!quote) return;
                let ref = quote.getAttribute("data-ref");
                let target = ref && comments.querySelector('.cmt[data-id="' + ref + '"]');
                if (!target) return;
                target.scrollIntoView({ behavior: "smooth", block: "center" });
                target.classList.add("cmt-flash");
                setTimeout(function () { target.classList.remove("cmt-flash"); }, 1600);
            });
        },
        update: function (element, controller, list, options) {
            let root = element.comments;
            renderPinnedMessages(element, list);
            while (root.lastElementChild) root.removeChild(root.lastElementChild);

            if (!list || !list.length) {
                let empty = document.createElement("div");
                empty.className = "cmt-empty";
                empty.innerHTML = '<i class="bi bi-chat-left-text"></i><span>No comments yet</span>';
                root.appendChild(empty);
                return;
            }

            for (const comment of list) {
                let item = document.createElement("div");
                item.className = "cmt";
                if (comment.isOwnComment) item.classList.add("cmt-own");
                if (comment.sdCommentId !== undefined && comment.sdCommentId !== null) item.dataset.id = comment.sdCommentId;

                let avatar = document.createElement("div");
                avatar.className = "cmt-avatar";
                avatar.style.setProperty("--ahue", hueOf(comment.nameUser));
                avatar.textContent = initialsOf(comment.nameUser);
                avatar.title = comment.nameUser || "";
                item.appendChild(avatar);

                let main = document.createElement("div");
                main.className = "cmt-main";
                item.appendChild(main);

                let actions = document.createElement("div");
                actions.className = "cmt-actions";
                actions.appendChild(iconButton("cmt-reply", "bi bi-reply", "Ответить", function () {
                    let formRoot = item.closest(".form");
                    (formRoot || document).dispatchEvent(new CustomEvent("sd-reply-select", {
                        bubbles: true,
                        detail: {
                            id: comment.sdCommentId, name: sdPlainText(comment.nameUser),
                            text: sdPlainText(comment.sdText), formRoot: formRoot
                        }
                    }));
                }));
                actions.appendChild(iconButton(
                    "cmt-pin" + (comment.boardCommentPinned ? " cmt-pin-active" : ""),
                    comment.boardCommentPinned ? "bi bi-pin-angle-fill" : "bi bi-pin-angle",
                    comment.boardCommentPinned ? "Открепить сообщение" : "Закрепить сообщение",
                    function () {
                        if (boardCommentActionBlocked()) return;
                        controller.changeProperty("toggleBoardCommentPin", comment);
                    }
                ));
                if (comment.canEditBoardComment) {
                    actions.appendChild(iconButton("cmt-edit", "bi bi-pencil", "Редактировать", function () {
                        if (boardCommentActionBlocked()) return;
                        controller.changeProperty("editBoardComment", comment);
                    }));
                }
                if (comment.isOwnComment) {
                    actions.appendChild(iconButton("cmt-delete", "bi bi-trash", "Удалить", function () {
                        if (boardCommentActionBlocked()) return;
                        controller.changeProperty("removeBoardComment", comment);
                    }));
                }
                main.appendChild(actions);

                let message = document.createElement("div");
                message.className = "cmt-message ql-editor ql-bubble";
                message.innerHTML = comment.sdText;
                let attachments = message.querySelectorAll(".cmt-files");
                for (const attachment of attachments) message.appendChild(attachment);
                for (const table of Array.from(message.querySelectorAll(".ql-table-better"))) {
                    let scroll = document.createElement("div");
                    scroll.className = "cmt-table-scroll";
                    table.parentNode.insertBefore(scroll, table);
                    scroll.appendChild(table);
                }
                if (message.querySelector(".sd-board-comment"))
                    for (const image of Array.from(message.querySelectorAll(".cmt-attachment-image")))
                        imageAttachmentToPreview(image);
                main.appendChild(message);

                let time = document.createElement("span");
                time.className = "cmt-time";
                time.textContent = formatCommentDateTime(comment.dateTime);
                time.setAttribute("title", comment.textTimeDuration || comment.dateTime || "");
                main.appendChild(time);

                root.appendChild(item);
            }

            const byId = {};
            root.querySelectorAll(".cmt[data-id]").forEach(el => { byId[el.dataset.id] = el; });
            root.querySelectorAll(".cmt-quote").forEach(q => {
                const target = byId[q.getAttribute("data-ref")];
                const targetMsg = target && target.querySelector(".cmt-message");
                if (!targetMsg) return;
                const clone = targetMsg.cloneNode(true);
                clone.querySelectorAll(".cmt-quote, .cmt-files").forEach(x => x.remove());
                const text = sdPlainText(clone.innerHTML);
                if (!text) return;
                const preview = document.createElement("span");
                preview.className = "cmt-quote-preview";
                preview.textContent = text.length > 90 ? text.slice(0, 90) + "…" : text;
                q.appendChild(preview);
            });
        },
        clear: function (element) {
        }
    }
}

function sdTaskCommentEditor() {
    var CDN = {
        mentionCss: 'https://cdn.jsdelivr.net/npm/quill-mention@6.1.1/dist/quill.mention.min.css',
        mentionJs:  'https://cdn.jsdelivr.net/npm/quill-mention@6.1.1/dist/quill.mention.min.js',
        tableCss:   'https://cdn.jsdelivr.net/npm/quill-table-better@1.2.3/dist/quill-table-better.css',
        tableJs:    'https://cdn.jsdelivr.net/npm/quill-table-better@1.2.3/dist/quill-table-better.js'
    };

    var MAX_FILES = 10;

    function addCss(href) {
        if (document.querySelector('link[data-cmt="' + href + '"]')) return;
        var l = document.createElement('link');
        l.rel = 'stylesheet';
        l.href = href;
        l.setAttribute('data-cmt', href);
        document.head.appendChild(l);
    }

    function addScript(src) {
        return new Promise(function (resolve, reject) {
            var ex = document.querySelector('script[data-cmt="' + src + '"]');
            if (ex) {
                if (ex.getAttribute('data-loaded')) resolve();
                else {
                    ex.addEventListener('load', function () { resolve(); });
                    ex.addEventListener('error', function () { reject(new Error('load failed: ' + src)); });
                }
                return;
            }
            var s = document.createElement('script');
            s.src = src;
            s.setAttribute('data-cmt', src);
            s.onload = function () { s.setAttribute('data-loaded', '1'); resolve(); };
            s.onerror = function () { reject(new Error('load failed: ' + src)); };
            document.head.appendChild(s);
        });
    }

    function waitForQuill() {
        return new Promise(function (resolve, reject) {
            var tries = 0;
            (function poll() {
                if (window.Quill) { resolve(); return; }
                if (++tries > 120) { reject(new Error('lsFusion window.Quill not found')); return; }
                setTimeout(poll, 50);
            })();
        });
    }

    var libsPromise = null;
    function ensureLibs() {
        if (!libsPromise) {
            addCss(CDN.mentionCss);
            addCss(CDN.tableCss);
            libsPromise = waitForQuill().then(function () {
                return Promise.all([addScript(CDN.mentionJs), addScript(CDN.tableJs)]);
            });
        }
        return libsPromise;
    }

    function registerMention() {
        var Quill = window.Quill;
        try {
            if (Quill.imports && Quill.imports['modules/mention']) return true;
            var cand = window.QuillMention || window.quillMention || window.Mention;
            var mod = cand && (cand.default || cand.Mention || cand);
            if (mod) { Quill.register('modules/mention', mod); return true; }
        } catch (e) { /* ignore */ }
        return !!(Quill.imports && Quill.imports['modules/mention']);
    }

    function registerTableBetter() {
        var Quill = window.Quill;
        if (Quill.imports && Quill.imports['modules/table-better'])
            return Quill.imports['modules/table-better'];
        var module = window.QuillTableBetter;
        if (!module) throw new Error('quill-table-better not available');
        Quill.register({ 'modules/table-better': module }, true);
        var registered = Quill.imports && Quill.imports['modules/table-better'];
        if (!registered) throw new Error('quill-table-better registration failed');
        return registered;
    }

    function currentHtml(quill) {
        if (!quill.getText().trim().length) return '';
        var root = quill.root;
        if (!root.querySelector('.ql-table-temporary')) return root.innerHTML;
        var copy = root.cloneNode(true);
        copy.querySelectorAll('.ql-table-temporary').forEach(function (temporary) {
            temporary.remove();
        });
        return copy.innerHTML;
    }

    function tableFromClipboard(clipboard) {
        var html = clipboard.getData('text/html') || '';
        var text = clipboard.getData('text/plain') || '';
        if (/<table\b/i.test(html)) return { html: html, text: text };
        if (text.indexOf('\t') < 0) return null;

        var rows = text.replace(/\r\n?/g, '\n').split('\n');
        if (rows.length > 1 && rows[rows.length - 1] === '') rows.pop();
        var table = document.createElement('table');
        var body = document.createElement('tbody');
        rows.forEach(function (rowText) {
            var row = document.createElement('tr');
            rowText.split('\t').forEach(function (cellText) {
                var cell = document.createElement('td');
                cell.textContent = cellText;
                row.appendChild(cell);
            });
            body.appendChild(row);
        });
        table.appendChild(body);
        return { html: table.outerHTML, text: text };
    }

    function pasteTableHtml(quill, html, text) {
        var range = quill.getSelection(true);
        if (!range) return false;

        var pasted = quill.clipboard.convert({ html: html, text: text });
        if (!pasted || !pasted.length()) return false;

        var Quill = window.Quill;
        var Delta = Quill.import('delta');
        var change = new Delta()
            .retain(range.index)
            .delete(range.length)
            .concat(pasted);
        quill.updateContents(change, Quill.sources.USER);
        quill.setSelection(range.index + pasted.length(), Quill.sources.SILENT);
        quill.scrollSelectionIntoView();
        return true;
    }

    function setComposerStatus(element, message) {
        if (!element.attachmentStatus) return;
        element.attachmentStatus.hidden = false;
        if (element.sendOnEnter) {
            if (!element.attachmentNotice) {
                element.attachmentNotice = document.createElement('span');
                element.attachmentNotice.className = 'comment-editor-attachment-notice';
            }
            element.attachmentNotice.textContent = message;
            element.attachmentStatus.appendChild(element.attachmentNotice);
        } else {
            element.attachmentStatus.textContent = message;
        }
    }

    function isCommentComposer(element) {
        return element.mode === 'composer' || element.mode === 'edit';
    }

    function composerFiles(element) {
        if (element.mode === 'edit')
            return (element.existingAttachments || []).concat(element.attachmentData || []);
        return Array.isArray(element.files) ? element.files : [];
    }

    function sendComposerChange(element, value) {
        var ctrl = element.updController;
        if (!ctrl || typeof ctrl.change !== 'function') {
            setComposerStatus(element, 'Редактор ещё не готов.');
            return false;
        }
        ctrl.change(value);
        return true;
    }

    function sendComposerMessage(element) {
        if (!element.quill || !isCommentComposer(element) || !element.sendOnEnter) return;
        if (element.uploadingFiles) {
            setComposerStatus(element, 'Дождитесь окончания загрузки файлов.');
            return;
        }
        if (element.flushTimer) {
            clearTimeout(element.flushTimer);
            element.flushTimer = null;
        }

        var html = currentHtml(element.quill);
        var attachments = Array.isArray(element.attachmentData) ? element.attachmentData : [];
        var removedAttachments = element.mode === 'edit'
            ? (element.removedAttachmentIds || [])
            : [];
        if (element.mode === 'edit' &&
            (composerFiles(element).length > MAX_FILES || removedAttachments.length > MAX_FILES)) {
            setComposerStatus(element, 'В сообщении больше ' + MAX_FILES + ' файлов — сохранить его редактирование нельзя.');
            return;
        }
        if (!html && !composerFiles(element).length && !removedAttachments.length) return;
        var payload = { kind: element.mode === 'edit' ? 'edit' : 'send', text: html };
        if (element.mode !== 'edit' && element.replyTarget != null) {
            var replyId = String(element.replyTarget);
            if (/^\d+$/.test(replyId)) payload.replyId = replyId;
            else {
                setComposerStatus(element, 'Не удалось определить исходное сообщение для ответа.');
                return;
            }
        }
        removedAttachments.forEach(function (fileId, index) {
            payload['removeId' + (index + 1)] = fileId;
        });
        attachments.forEach(function (file, index) {
            var slot = index + 1;
            payload['name' + slot] = file.name || '';
            payload['ext' + slot] = file.extension || '';
            payload['data' + slot] = file.data || '';
        });
        if (sendComposerChange(element, payload))
            element.lastSent = html;
    }

    function readAttachmentFile(file) {
        var fileName = file.name || 'pasted-image';
        var dot = fileName.lastIndexOf('.');
        var extension = dot > 0 ? fileName.substring(dot + 1) : '';
        if (!extension && file.type && file.type.indexOf('image/') === 0) {
            extension = file.type.substring(6).split('+')[0];
            if (extension === 'jpeg') extension = 'jpg';
        }
        var name = dot > 0 ? fileName.substring(0, dot) : fileName;
        return new Promise(function (resolve, reject) {
            var reader = new FileReader();
            reader.onload = function (event) {
                var result = String(event.target.result || '');
                var comma = result.indexOf(',');
                var encoded = comma < 0 ? result : result.substring(comma + 1);
                if ((encoded.length % 4) > 0) encoded += '='.repeat(4 - (encoded.length % 4));
                if (!encoded) {
                    reject(new Error('Файл пустой: ' + fileName));
                    return;
                }
                resolve({
                    name: name,
                    extension: extension,
                    data: encoded
                });
            };
            reader.onerror = function () {
                reject(new Error('Не удалось прочитать файл: ' + fileName));
            };
            reader.readAsDataURL(file);
        });
    }

    function attachmentLabel(file) {
        return (file.name || 'Вложение') + (file.extension ? '.' + file.extension : '');
    }

    function attachmentIcon(file) {
        var extension = (file.extension || '').toLowerCase();
        if (['jpg', 'jpeg', 'png', 'gif', 'webp', 'bmp', 'svg'].indexOf(extension) >= 0)
            return 'bi bi-image';
        if (extension === 'pdf') return 'bi bi-file-earmark-pdf';
        return 'bi bi-file-earmark';
    }

    function removeAttachment(element, index) {
        var files = composerFiles(element);
        if (index < 0 || index >= files.length) {
            setComposerStatus(element, 'Не удалось подготовить вложение к удалению.');
            return;
        }

        if (element.mode === 'edit') {
            var existing = element.existingAttachments || [];
            if (index < existing.length) {
                if (existing[index].id == null) {
                    setComposerStatus(element, 'Не удалось подготовить вложение к удалению.');
                    return;
                }
                element.removedAttachmentIds = (element.removedAttachmentIds || []).concat([existing[index].id]);
                element.existingAttachments = existing.filter(function (file, fileIndex) { return fileIndex !== index; });
            } else {
                var newIndex = index - existing.length;
                element.attachmentData = (element.attachmentData || []).filter(function (file, fileIndex) {
                    return fileIndex !== newIndex;
                });
            }
        } else {
            var remaining = (element.attachmentData || []).filter(function (file, fileIndex) { return fileIndex !== index; });
            element.attachmentData = remaining;
            element.files = remaining.map(function (file) {
                return { name: file.name, extension: file.extension };
            });
        }
        updateComposerToolbar(element);
    }

    function uploadAttachmentFiles(element, files) {
        var selected = Array.prototype.slice.call(files || []);
        if (!selected.length) return;

        element.uploadingFiles = (element.uploadingFiles || 0) + 1;
        if (element.fileInput) element.fileInput.disabled = true;
        if (element.sendButton) element.sendButton.disabled = true;
        if (element.cancelButton) element.cancelButton.disabled = true;
        setComposerStatus(element, 'Чтение файлов…');
        Promise.all(selected.map(readAttachmentFile)).then(function (uploadedFiles) {
            var existingCount = element.mode === 'edit' ? (element.existingAttachments || []).length : 0;
            var attachments = (element.attachmentData || []).concat(uploadedFiles);
            var overflow = false;
            if (existingCount + attachments.length > MAX_FILES) {
                attachments = attachments.slice(0, Math.max(0, MAX_FILES - existingCount));
                overflow = true;
            }
            element.attachmentData = attachments;
            if (element.mode !== 'edit')
                element.files = attachments.map(function (file) {
                    return { name: file.name, extension: file.extension };
                });
            element.uploadingFiles = Math.max(0, element.uploadingFiles - 1);
            if (element.fileInput) element.fileInput.disabled = false;
            updateComposerToolbar(element);
            if (overflow)
                setComposerStatus(element, 'Не больше ' + MAX_FILES + ' файлов в одном сообщении: лишние не добавлены.');
        }, function (error) {
            element.uploadingFiles = Math.max(0, element.uploadingFiles - 1);
            if (element.fileInput) element.fileInput.disabled = false;
            updateComposerToolbar(element);
            setComposerStatus(element, error.message || 'Не удалось прочитать файлы.');
        });
    }

    function hasDraggedFiles(dataTransfer) {
        if (!dataTransfer) return false;
        if (dataTransfer.files && dataTransfer.files.length) return true;
        var types = dataTransfer.types;
        if (!types) return false;
        for (var i = 0; i < types.length; i++) {
            if (types[i] === 'Files') return true;
        }
        return false;
    }

    function updateComposerToolbar(element) {
        var isComposer = element.mode === 'composer';
        var isEditing = element.mode === 'edit';
        var canCompose = isCommentComposer(element);
        var files = composerFiles(element);
        var labels = files.map(attachmentLabel);
        var hasFiles = files.length > 0;
        if (element.sendButton)
            element.sendButton.hidden = !canCompose || !element.sendOnEnter;
        if (element.sendButton)
            element.sendButton.disabled = !!element.uploadingFiles;
        if (element.cancelButton)
            element.cancelButton.hidden = !isEditing;
        if (element.cancelButton)
            element.cancelButton.disabled = !!element.uploadingFiles;
        if (element.sendIcon) {
            element.sendIcon.className = isEditing ? 'bi bi-check-lg' : 'bi bi-send-fill';
            element.sendButton.title = isEditing ? 'Сохранить изменения' : 'Отправить сообщение';
            element.sendButton.setAttribute('aria-label', element.sendButton.title);
        }
        if (isComposer || isEditing) {
            element.classList.add('comment-editor-composer-field');
            if (element.host) element.host.classList.add('comment-editor-composer');
        } else {
            element.classList.remove('comment-editor-composer-field');
            if (element.host) element.host.classList.remove('comment-editor-composer');
        }
        if (element.host) element.host.classList.toggle('comment-editor-edit', isEditing);
        if (element.attachButton) element.attachButton.hidden = !canCompose;
        if (element.clearButton)
            element.clearButton.hidden = !isComposer || !hasFiles || element.sendOnEnter;
        if (element.cleanButton) element.cleanButton.hidden = !!element.sendOnEnter;
        if (element.attachmentStatus) {
            var statusParent = element.sendOnEnter ? element.host : element.toolbar;
            if (statusParent && element.attachmentStatus.parentElement !== statusParent)
                statusParent.appendChild(element.attachmentStatus);
            if (element.sendOnEnter) {
                element.attachmentStatus.classList.remove('comment-editor-attachment-name');
                element.attachmentStatus.classList.add('comment-editor-attachment-list');
            } else {
                element.attachmentStatus.classList.remove('comment-editor-attachment-list');
                element.attachmentStatus.classList.add('comment-editor-attachment-name');
            }
            element.attachmentStatus.hidden = !canCompose || !hasFiles;
            while (element.attachmentStatus.firstChild)
                element.attachmentStatus.removeChild(element.attachmentStatus.firstChild);
            element.attachmentNotice = null;
            if (element.sendOnEnter) {
                files.forEach(function (file, index) {
                    var item = document.createElement('div');
                    item.className = 'comment-editor-attachment-item';
                    item.title = attachmentLabel(file);

                    var icon = document.createElement('i');
                    icon.className = attachmentIcon(file);
                    icon.setAttribute('aria-hidden', 'true');
                    item.appendChild(icon);

                    var name = document.createElement('span');
                    name.className = 'comment-editor-attachment-label';
                    name.textContent = attachmentLabel(file);
                    item.appendChild(name);

                    var removeButton = document.createElement('button');
                    removeButton.type = 'button';
                    removeButton.className = 'comment-editor-remove-file';
                    removeButton.textContent = '×';
                    removeButton.title = 'Удалить ' + attachmentLabel(file);
                    removeButton.setAttribute('aria-label', 'Удалить ' + attachmentLabel(file));
                    removeButton.addEventListener('mousedown', function (event) {
                        event.preventDefault();
                        event.stopPropagation();
                    });
                    removeButton.addEventListener('click', function (event) {
                        event.preventDefault();
                        event.stopPropagation();
                        removeAttachment(element, index);
                    });
                    item.appendChild(removeButton);
                    element.attachmentStatus.appendChild(item);
                });
            } else {
                element.attachmentStatus.textContent = files.length === 1
                    ? labels[0]
                    : hasFiles ? 'Прикреплено файлов: ' + files.length : '';
            }
            element.attachmentStatus.title = labels.join('\n');
        }
    }

    function initComposerToolbar(element, quill) {
        var toolbar = quill.getModule('toolbar').container;
        element.toolbar = toolbar;
        element.attachButton = toolbar.querySelector('.ql-attachment');
        element.clearButton = toolbar.querySelector('.ql-clearfile');
        element.cleanButton = toolbar.querySelector('.ql-clean');

        if (element.attachButton) {
            element.attachButton.innerHTML = '<svg viewBox="0 0 18 18" aria-hidden="true"><path class="ql-stroke" d="M6.5 13.5l5.7-5.7a3 3 0 0 0-4.2-4.2l-5 5a4.5 4.5 0 0 0 6.4 6.4l5.2-5.2"></path></svg>';
            element.attachButton.title = 'Прикрепить файлы';
            element.attachButton.setAttribute('aria-label', 'Прикрепить файлы');
        }
        if (element.clearButton) {
            element.clearButton.textContent = '×';
            element.clearButton.title = 'Убрать все вложения';
            element.clearButton.setAttribute('aria-label', 'Убрать все вложения');
        }

        element.attachmentStatus = document.createElement('span');
        element.attachmentStatus.className = 'comment-editor-attachment-name';
        element.attachmentStatus.setAttribute('role', 'status');
        element.attachmentStatus.setAttribute('aria-live', 'polite');
        toolbar.appendChild(element.attachmentStatus);

        element.fileInput = document.createElement('input');
        element.fileInput.type = 'file';
        element.fileInput.multiple = true;
        element.fileInput.hidden = true;
        element.host.appendChild(element.fileInput);
        element.fileInput.addEventListener('change', function () {
            var files = Array.prototype.slice.call(element.fileInput.files || []);
            element.fileInput.value = '';
            if (files && files.length) uploadAttachmentFiles(element, files);
        });

        element.sendButton = document.createElement('button');
        element.sendButton.type = 'button';
        element.sendButton.className = 'comment-editor-send';
        element.sendButton.title = 'Отправить сообщение';
        element.sendButton.setAttribute('aria-label', 'Отправить сообщение');
        var sendIcon = document.createElement('i');
        sendIcon.className = 'bi bi-send-fill';
        sendIcon.setAttribute('aria-hidden', 'true');
        element.sendButton.appendChild(sendIcon);
        element.sendIcon = sendIcon;
        element.sendButton.addEventListener('mousedown', function (event) {
            event.preventDefault();
            event.stopPropagation();
        });
        element.sendButton.addEventListener('click', function (event) {
            event.preventDefault();
            event.stopPropagation();
            sendComposerMessage(element);
        });

        var inputContainer = quill.root.parentElement;
        if (!inputContainer) throw new Error('Не удалось найти строку ввода комментария.');
        inputContainer.appendChild(element.sendButton);

        element.cancelButton = document.createElement('button');
        element.cancelButton.type = 'button';
        element.cancelButton.className = 'comment-editor-cancel';
        element.cancelButton.textContent = 'Отмена';
        element.cancelButton.title = 'Отменить редактирование';
        element.cancelButton.setAttribute('aria-label', 'Отменить редактирование');
        element.cancelButton.hidden = true;
        element.cancelButton.addEventListener('mousedown', function (event) {
            event.preventDefault();
            event.stopPropagation();
        });
        element.cancelButton.addEventListener('click', function (event) {
            event.preventDefault();
            event.stopPropagation();
            sendComposerChange(element, { kind: 'cancel' });
        });
        inputContainer.appendChild(element.cancelButton);

        element.files = [];
        element.attachmentData = [];
        element.existingAttachments = [];
        element.removedAttachmentIds = [];
        element.uploadingFiles = 0;
        updateComposerToolbar(element);
    }

    function flush(element) {
        if (element.flushTimer) { clearTimeout(element.flushTimer); element.flushTimer = null; }
        if (!element.quill) return;
        var ctrl = element.updController;
        if (!ctrl) return;
        var isComposer = isCommentComposer(element);
        if (isComposer && typeof ctrl.change !== 'function') {
            setComposerStatus(element, 'Редактор не может сохранить изменения.');
            return;
        }
        if (!isComposer && typeof ctrl.changeValue !== 'function') return;
        var html = currentHtml(element.quill);
        if (html === element.lastSent) return;
        element.lastSent = html;
        if (isComposer && typeof ctrl.change === 'function')
            ctrl.change({ kind: 'text', text: html });
        else if (typeof ctrl.changeValue === 'function')
            ctrl.changeValue(html);
    }

    function applyValue(element, value) {
        if (!value) return;
        element.users = (Array.isArray(value.users) ? value.users : [])
            .map(function (name) { return { id: name, value: name }; });
        var previousMode = element.mode || 'dialog';
        var nextMode = value.mode || 'dialog';
        var enteringEdit = nextMode === 'edit' && previousMode !== 'edit';
        var leavingEdit = previousMode === 'edit' && nextMode !== 'edit';
        if (enteringEdit && previousMode === 'composer' && element.quill) {
            if (element.flushTimer) {
                clearTimeout(element.flushTimer);
                element.flushTimer = null;
                flush(element);
            }
            element.savedDraft = {
                html: currentHtml(element.quill),
                files: (element.files || []).slice(),
                attachmentData: (element.attachmentData || []).slice(),
                lastSent: element.lastSent
            };
        }
        if (enteringEdit) {
            element.existingAttachments = Array.isArray(value.files) ? value.files.slice() : [];
            element.removedAttachmentIds = [];
            element.attachmentData = [];
            element.editId = value.editId;
        } else if (leavingEdit) {
            element.existingAttachments = [];
            element.removedAttachmentIds = [];
            element.editId = null;
        }
        element.mode = nextMode;
        element.sendOnEnter = value.sendOnEnter === true;
        if (Array.isArray(value.files) && nextMode !== 'edit' && !leavingEdit &&
            !(element.attachmentData || []).length) element.files = value.files;
        else if (!Array.isArray(element.files)) element.files = [];
        if (!Array.isArray(element.attachmentData)) element.attachmentData = [];
        var q = element.quill;
        if (!q) {
            updateComposerToolbar(element);
            return;
        }
        if (!element.contentInit) {
            element.contentInit = true;
            element.resetVersion = value.resetVersion;
            element.isNewTask = value.isNewTask === true;
            var incoming = value.text || '';
            if (incoming) q.clipboard.dangerouslyPasteHTML(incoming);
            element.lastSent = incoming;
        } else {
            var taskWasJustSaved = element.isNewTask === true && value.isNewTask !== true;
            element.isNewTask = value.isNewTask === true;
            if (taskWasJustSaved) {
                element.resetVersion = value.resetVersion;
                if (nextMode === 'composer') {
                    q.setText('');
                    element.lastSent = '';
                    hideReplyBar(element);
                }
            } else if (value.resetVersion !== element.resetVersion) {
                element.resetVersion = value.resetVersion;
                if (nextMode === 'edit') {
                    q.setText('');
                    if (value.text) q.clipboard.dangerouslyPasteHTML(value.text);
                    element.lastSent = value.text || '';
                } else if (leavingEdit && element.savedDraft) {
                    var draft = element.savedDraft;
                    q.setText('');
                    if (draft.html) q.clipboard.dangerouslyPasteHTML(draft.html);
                    element.lastSent = draft.lastSent;
                    element.files = draft.files;
                    element.attachmentData = draft.attachmentData;
                    element.savedDraft = null;
                } else if (nextMode === 'composer') {
                    q.setText('');
                    element.lastSent = '';
                    hideReplyBar(element);
                    element.attachmentData = [];
                    element.files = [];
                }
            }
        }
        updateComposerToolbar(element);
    }

    function chooseAttachment(element) {
        if (isCommentComposer(element) && element.fileInput) element.fileInput.click();
    }

    function clearAttachment(element) {
        if (!isCommentComposer(element) || !composerFiles(element).length) return;
        element.files = [];
        element.attachmentData = [];
        element.existingAttachments = [];
        updateComposerToolbar(element);
    }

    function initEditor(element, controller) {
        var Quill = window.Quill;
        if (!Quill) throw new Error('Quill not available');
        registerMention();
        var TableBetter = registerTableBetter();

        var editorDiv = document.createElement('div');
        element.host.appendChild(editorDiv);

        var quill = new Quill(editorDiv, {
            theme: 'snow',
            placeholder: 'Напишите комментарий… (введите @ для упоминания)',
            bounds: editorDiv,
            modules: {
                table: false,
                'table-better': {
                    language: 'ru_RU',
                    menus: ['copy'],
                    toolbarTable: false
                },
                keyboard: {
                    bindings: TableBetter.keyboardBindings
                },
                toolbar: {
                    container: [
                        ['bold', 'italic', 'underline', 'strike'],
                        ['link'],
                        ['attachment', 'clearfile', 'clean']
                    ],
                    handlers: {
                        attachment: function () { chooseAttachment(element); },
                        clearfile: function () { clearAttachment(element); }
                    }
                },
                mention: {
                    positioningStrategy: 'fixed',
                    allowedChars: /^[0-9A-Za-zÀ-ɏЀ-ӿ\s.,'\-]*$/,
                    mentionDenotationChars: ['@'],
                    spaceAfterInsert: true,
                    source: function (searchTerm, renderList) {
                        var users = element.users || [];
                        var term = (searchTerm || '').toLowerCase();
                        var matches = term
                            ? users.filter(function (u) { return (u.value || '').toLowerCase().indexOf(term) !== -1; })
                            : users;
                        renderList(matches.slice(0, 20), searchTerm);
                    }
                }
            }
        });
        element.quill = quill;
        initComposerToolbar(element, quill);
        editorDiv.addEventListener('paste', function (event) {
            if (!isCommentComposer(element) || !event.clipboardData) return;

            var clipboard = event.clipboardData;
            var table = tableFromClipboard(clipboard);
            if (table) {
                event.preventDefault();
                event.stopPropagation();
                if (!pasteTableHtml(quill, table.html, table.text))
                    setComposerStatus(element, 'Не удалось вставить таблицу из буфера обмена.');
                return;
            }

            var imageFiles = [];
            var items = clipboard.items || [];
            for (var i = 0; i < items.length; i++) {
                var item = items[i];
                if (item.kind === 'file' && item.type && item.type.indexOf('image/') === 0) {
                    var imageFile = item.getAsFile();
                    if (imageFile) imageFiles.push(imageFile);
                }
            }
            if (!imageFiles.length) {
                var files = clipboard.files || [];
                for (var j = 0; j < files.length; j++) {
                    if (files[j].type && files[j].type.indexOf('image/') === 0) {
                        imageFiles.push(files[j]);
                    }
                }
            }
            if (!imageFiles.length) return;

            event.preventDefault();
            event.stopPropagation();
            uploadAttachmentFiles(element, imageFiles);
        }, true);

        quill.root.addEventListener('dragenter', function (event) {
            if (!isCommentComposer(element) || !element.sendOnEnter || !hasDraggedFiles(event.dataTransfer)) return;
            event.preventDefault();
            event.stopPropagation();
            element.host.classList.add('comment-editor-drop-active');
        });
        quill.root.addEventListener('dragover', function (event) {
            if (!isCommentComposer(element) || !element.sendOnEnter || !hasDraggedFiles(event.dataTransfer)) return;
            event.preventDefault();
            event.stopPropagation();
            if (event.dataTransfer) event.dataTransfer.dropEffect = 'copy';
        });
        quill.root.addEventListener('dragleave', function (event) {
            if (!element.sendOnEnter || (event.relatedTarget && quill.root.contains(event.relatedTarget))) return;
            element.host.classList.remove('comment-editor-drop-active');
        });
        quill.root.addEventListener('drop', function (event) {
            if (!isCommentComposer(element) || !element.sendOnEnter || !hasDraggedFiles(event.dataTransfer)) return;
            event.preventDefault();
            event.stopPropagation();
            element.host.classList.remove('comment-editor-drop-active');

            var files = event.dataTransfer.files;
            if (files.length) {
                uploadAttachmentFiles(element, files);
            } else {
                setComposerStatus(element, 'Не удалось получить файл из перетаскивания.');
            }
        });

        quill.on('text-change', function (delta, oldDelta, source) {
            if (source !== 'user') return;
            if (element.flushTimer) clearTimeout(element.flushTimer);
            element.flushTimer = setTimeout(function () { flush(element); }, 400);
        });
        quill.root.addEventListener('blur', function () { flush(element); });

        quill.root.addEventListener('keydown', function (e) {
            if (e.key !== 'Enter' || !isCommentComposer(element) || !element.sendOnEnter ||
                e.shiftKey || e.isComposing || e.keyCode === 229) return;

            var tableModule = element.quill.getModule('table-better');
            if (tableModule && tableModule.getTable()[0]) return;

            var mentionMenu = element.host.querySelector('.ql-mention-list-container') ||
                document.querySelector('body > .ql-mention-list-container');
            if (mentionMenu) {
                var menuStyle = window.getComputedStyle(mentionMenu);
                var menuRect = mentionMenu.getBoundingClientRect();
                if (menuStyle.display !== 'none' && menuStyle.visibility !== 'hidden' &&
                    menuRect.width > 0 && menuRect.height > 0) return;
            }

            e.preventDefault();
            e.stopImmediatePropagation();
            if (e.repeat) return;

            sendComposerMessage(element);
        }, true);

        quill.root.addEventListener('keydown', function (e) {
            if (e.key === 'Enter') e.stopPropagation();
        });

        quill.root.addEventListener('mousedown', function (e) { e.stopPropagation(); });
        quill.root.addEventListener('dblclick', function (e) { e.stopPropagation(); });

        element.ready = true;
        if (element.pending) applyValue(element, element.pending);
        if (element.mode !== 'composer')
            setTimeout(function () {
                if (element.mode !== 'composer') try { quill.focus(); } catch (e) {}
            }, 60);
    }

    function hideReplyBar(element) {
        if (element.replyBar) { element.replyBar.remove(); element.replyBar = null; }
        element.replyTarget = null;
    }

    function showReplyBar(element, detail) {
        if (!element.ready || !element.host || element.mode !== 'composer') return;
        if (detail.formRoot && detail.formRoot !== element.closest('.form')) return;
        element.replyTarget = detail && detail.id != null ? detail.id : null;
        if (!element.replyBar) {
            element.replyBar = document.createElement('div');
            element.replyBar.className = 'comment-reply-bar';
            element.host.parentNode.insertBefore(element.replyBar, element.host);
        }
        var bar = element.replyBar;
        while (bar.firstChild) bar.removeChild(bar.firstChild);
        var icon = document.createElement('i');
        icon.className = 'bi bi-reply';
        bar.appendChild(icon);
        var label = document.createElement('span');
        label.className = 'comment-reply-label';
        label.appendChild(document.createTextNode('Ответ: '));
        var who = document.createElement('b');
        who.textContent = (detail && detail.name) || '';
        label.appendChild(who);
        bar.appendChild(label);
        var text = (detail && detail.text) || '';
        if (text) {
            var preview = document.createElement('span');
            preview.className = 'comment-reply-preview';
            preview.textContent = text.length > 100 ? text.slice(0, 100) + '…' : text;
            preview.title = text;
            bar.appendChild(preview);
        }
        bar.appendChild(makeReplyCancel(element));
    }

    function makeReplyCancel(element) {
        var cancel = document.createElement('button');
        cancel.type = 'button';
        cancel.className = 'comment-reply-cancel';
        cancel.title = 'Отменить ответ';
        var cross = document.createElement('i');
        cross.className = 'bi bi-x-lg';
        cancel.appendChild(cross);
        cancel.addEventListener('click', function () {
            hideReplyBar(element);
        });
        return cancel;
    }

    return {
        render: function (element, controller) {
            element.classList.add('comment-editor-field');
            var host = document.createElement('div');
            host.className = 'comment-editor';
            element.appendChild(host);
            element.host = host;
            element.ready = false;
            element.lastSent = '';
            element.mode = 'dialog';
            element.replyHandler = function (e) { showReplyBar(element, e.detail); };
            document.addEventListener('sd-reply-select', element.replyHandler);
            ensureLibs()
                .then(function () { initEditor(element, controller); })
                .catch(function (err) {
                    host.innerHTML = '<div class="comment-editor-error">Comment editor failed to load: ' + err.message + '</div>';
                });
        },
        update: function (element, controller, value) {
            element.updController = controller;
            element.pending = value;
            if (element.ready) applyValue(element, value);
        },
        clear: function (element) {
            if (element.flushTimer) clearTimeout(element.flushTimer);
            if (element.replyHandler) {
                document.removeEventListener('sd-reply-select', element.replyHandler);
                element.replyHandler = null;
            }
            hideReplyBar(element);
            element.quill = null;
            element.fileInput = null;
            element.attachButton = null;
            element.clearButton = null;
            element.cleanButton = null;
            element.sendButton = null;
            element.sendIcon = null;
            element.cancelButton = null;
            element.attachmentStatus = null;
            element.toolbar = null;
            element.contentInit = false;
            element.existingAttachments = [];
            element.removedAttachmentIds = [];
            element.savedDraft = null;
            element.editId = null;
            element.uploadingFiles = 0;
            if (element.host) element.host.innerHTML = '';
        }
    };
}
