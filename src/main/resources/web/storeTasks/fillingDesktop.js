function fillingDesktopPhotoGallery() {
    return {
        render: function (element) {
            const strip = document.createElement("div");
            strip.className = "filling-desktop-photo-list";
            element.appendChild(strip);
            element.photoStrip = strip;
        },
        update: function (element, controller, list) {
            const strip = element.photoStrip;
            strip.innerHTML = "";

            (list || []).forEach(function (item) {
                const src = item.photoSrc;
                if (typeof src !== "string" || !src) return;

                const card = document.createElement("div");
                card.className = "filling-desktop-photo-card";

                const link = document.createElement("a");
                link.className = "filling-desktop-photo-link";
                link.href = src;
                link.target = "_blank";
                link.rel = "noopener noreferrer";
                link.setAttribute("aria-label", "Открыть фото в полном размере");

                const image = document.createElement("img");
                image.className = "filling-desktop-photo-image";
                image.src = src;
                image.alt = "Фото";
                link.appendChild(image);
                card.appendChild(link);

                if (item.canDetachPhoto) {
                    const remove = document.createElement("button");
                    remove.type = "button";
                    remove.className = "filling-desktop-photo-remove";
                    remove.textContent = "×";
                    remove.title = "Открепить фото";
                    remove.setAttribute("aria-label", "Открепить фото");
                    remove.addEventListener("click", function (event) {
                        event.preventDefault();
                        event.stopPropagation();
                        controller.changeProperty("detachDesktopPhoto", item);
                    });
                    card.appendChild(remove);
                }

                strip.appendChild(card);
            });
        }
    };
}

function fillingDesktopPhotoUpload() {
    function sendFiles(files, controller, status) {
        var list = Array.prototype.slice.call(files || []);

        function readFile(index) {
            if (index >= list.length) return;
            var file = list[index];
            if (file.type && file.type.indexOf("image/") !== 0) {
                status.textContent = "Пропущен файл «" + file.name + "»: выберите изображение.";
                readFile(index + 1);
                return;
            }

            var reader = new FileReader();
            reader.onerror = function () {
                status.textContent = "Не удалось прочитать фото «" + file.name + "».";
                readFile(index + 1);
            };
            reader.onload = function (event) {
                var result = String(event.target.result || "");
                var comma = result.indexOf(",");
                var data = comma < 0 ? result : result.substring(comma + 1);
                if (!data) {
                    status.textContent = "Файл «" + file.name + "» пустой.";
                    readFile(index + 1);
                    return;
                }
                if ((data.length % 4) > 0) data += "=".repeat(4 - (data.length % 4));

                var dot = file.name.lastIndexOf(".");
                controller.change({
                    name: dot === -1 ? file.name : file.name.substring(0, dot),
                    extension: dot === -1 ? "" : file.name.substring(dot + 1),
                    data: data
                });
                readFile(index + 1);
            };
            reader.readAsDataURL(file);
        }

        status.textContent = "";
        readFile(0);
    }

    return {
        render: function (element) {
            var input = document.createElement("input");
            input.type = "file";
            input.multiple = true;
            input.accept = "image/*";
            input.hidden = true;

            var button = document.createElement("button");
            button.type = "button";
            button.className = "btn btn-outline-secondary btn-sm";
            button.textContent = "+ Добавить";
            button.title = "Можно выбрать несколько фото";
            button.setAttribute("aria-label", "Добавить несколько фото");
            button.addEventListener("click", function () {
                if (!button.disabled) input.click();
            });
            input.addEventListener("change", function () {
                if (input.files && input.files.length)
                    sendFiles(input.files, element.photoUploadController, status);
                input.value = "";
            });

            var status = document.createElement("span");
            status.className = "small text-danger";
            status.setAttribute("role", "status");
            status.setAttribute("aria-live", "polite");

            element.appendChild(input);
            element.appendChild(button);
            element.appendChild(status);
            element.photoUploadInput = input;
            element.photoUploadButton = button;
            element.photoUploadStatus = status;
        },
        update: function (element, controller) {
            var readonly = typeof controller.isReadOnly === "function" && controller.isReadOnly();
            element.photoUploadController = controller;
            element.photoUploadInput.disabled = !!readonly;
            element.photoUploadButton.disabled = !!readonly;
        }
    };
}
