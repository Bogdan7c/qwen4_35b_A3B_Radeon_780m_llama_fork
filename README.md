# Qwen4-35B-A3B-Uncensored на AMD Radeon 780M (RDNA 3) — 35–41+ tok/s на полном контексте 1M без потерь качества

Кастомные Vulkan/GLSL-патчи для [`llama.cpp`](https://github.com/ggml-org/llama.cpp), хирургическая imatrix-квантизация и готовые скрипты для запуска [`AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF`](https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF) на встроенной графике **AMD Radeon 780M (RDNA 3 `gfx1103`, Mesa RADV)** с **полным нативным контекстом `1,048,576` токенов** и без потери качества.

> **Главный результат на Ryzen 7 7840HS + Radeon 780M + 64 GiB DDR5-5600:**
> - **Без MTP (сток):** `15.9 t/s`
> - **Со стоковым MTP:** `22.3–29.2 t/s` (`22.9 t/s` на 34K-контексте)
> - **После всех патчей и тюнинга:** **`35–41.5 t/s`** (среднее по 5 холодным задачам **`36.4–37.1 t/s`**, длинный контекст 34K — **`40.4 t/s`**, повторяющиеся правки кода с `ngram-mod` — **`85+ t/s`**)
> - **Качество:** `PPL = 4.610 ± 0.271` против `4.574 ± 0.272` у стокового `AD-Q5_K_M` (`ΔPPL = +0.035`, `0.45σ`), **4/4 точных попадания** в 34K 4-игольном NIAH.

---

## Содержание

- [Итоговые замеры](#итоговые-замеры)
- [Требования к железу и Linux (GTT 48 GiB)](#требования-к-железу-и-linux-gtt-48-gib)
- [Быстрый старт с нуля](#быстрый-старт-с-нуля)
- [Как пользоваться](#как-пользоваться)
  - [1. Web UI и OpenAI-совместимый API](#1-web-ui-и-openai-совместимый-api)
  - [2. Интерактивный CLI](#2-интерактивный-cli)
  - [3. Подключение к OpenCode](#3-подключение-к-opencode)
  - [4. Переменные окружения и тонкая настройка](#4-переменные-окружения-и-тонкая-настройка)
- [Что именно пропатчено в `llama.cpp`](#что-именно-пропатчено-в-llamacpp)
- [Хирургическая квантизация `AD-Q4_K_M-Turbo`](#хирургическая-квантизация-ad-q4_k_m-turbo)
- [Что было проверено и отсеяно](#что-было-проверено-и-отсеяно)
- [Структура репозитория](#структура-репозитория)

---

## Итоговые замеры

Замеры на **AMD Ryzen 7 7840HS / Radeon 780M (`gfx1103`, Mesa RADV, `sclk 2700 MHz`, `DDR5-5600 ~77 GB/s`)**, полный контекст `-c 1048576`, `-ctk q8_0 -ctv q8_0` (KV-кэш с вращением Адамара):

| Конфигурация | Shard 1 | GTT / Своб. RAM | EN-текст | RU-текст | Python | C++20 + RU | OpenAPI YAML | Логика | 34K NIAH | PPL (`eval_corpus`) |
|---|---:|---:|---:|---:|---:|---:|---:|---:|---:|---:|
| Стоковый `AD-Q5_K_M` (без spec) | 26.35 GiB | 44.5 / 2.5 GiB | 15.9 t/s | — | 15.9 t/s | — | — | — | — | `4.574 ± 0.272` |
| Стоковый `AD-Q5_K_M` + MTP (`n_max=2`) | 26.35 GiB | 44.5 / 2.5 GiB | 22.3 t/s | 24.6 t/s | 29.2 t/s | — | — | — | 22.9 t/s | `4.574 ± 0.272` |
| Стоковый `AD-Q5_K_M` + только наши 0%-loss патчи | 26.35 GiB | 44.5 / 2.5 GiB | 29.2 t/s | 29.7 t/s | 31.0 t/s | — | — | — | — | `4.574 ± 0.272` |
| **`AD-Q4_K_M-Turbo` + все патчи (финал)** | **21.72 GiB** | **38.8 / 8.8 GiB** | **32.6–34.0 t/s** | **34.9–35.0 t/s** | **39.7–39.8 t/s** | **35.3–35.5 t/s** | **39.2–41.5 t/s** | **40.1 t/s** | **40.4 t/s (4/4)** | **`4.610 ± 0.271`** (`+0.035`, `0.45σ`) |

- **34,011-токенный 4-needle NIAH**: **4/4 точных попадания**, prefill **`239.9 t/s`**, decode **`40.39 t/s`** (`+76%` к исходным `22.9 t/s`).
- **Запас памяти**: `38.8 GiB` GTT (при лимите `48 GiB`) и `~8.8 GiB` свободной RAM после загрузки — хватает для удержания горячих страниц таблицы PLE в кэше ОС.

---

## Требования к железу и Linux (GTT 48 GiB)

- **CPU/GPU**: AMD Ryzen с iGPU RDNA 3 / RDNA 3.5 / RDNA 4 (протестировано на Ryzen 7 7840HS + Radeon 780M `gfx1103`).
- **RAM**: **64 GiB** (`~39 GiB` GTT + `~9 GiB` под кэш PLE и систему).
- **Диск**: ~65 GiB свободного места на время сборки модели (~36 GiB после автоочистки промежуточного шарда).
- **Увеличенный лимит GTT (`48 GiB`)**: по умолчанию ядро Linux ограничивает GTT половиной RAM (`32 GiB`), чего не хватит на модель + 1M KV-кэш (`38.8 GiB`). Добавьте параметр ядра в загрузчик (GRUB / systemd-boot / Limine):
  ```text
  amdgpu.gttsize=49152
  ```
  Проверить после перезагрузки:
  ```bash
  awk '{printf "%.2f GiB\n", $1/1024/1024/1024}' /sys/class/drm/card*/device/mem_info_gtt_total
  ```
- **Пакеты для сборки**:
  - Arch / CachyOS:
    ```bash
    sudo pacman -S --needed git cmake ninja base-devel vulkan-headers vulkan-icd-loader shaderc curl
    ```
  - Ubuntu / Debian:
    ```bash
    sudo apt install -y git cmake ninja-build build-essential libvulkan-dev glslc curl
    ```
    *(Если системный `SPIRV-Headers` отсутствует или устарел, `scripts/setup-llama.sh` автоматически соберёт локальный `deps/install`.)*

---

## Быстрый старт с нуля

```bash
# 1. Клонировать репозиторий
git clone https://github.com/Bogdan7c/qwen4_35b_A3B_Radeon_780m_llama_fork.git
cd qwen4_35b_A3B_Radeon_780m_llama_fork

# 2. Склонировать llama.cpp на проверенный коммит, применить патчи и собрать с Vulkan + Native
./scripts/setup-llama.sh

# 3. Скачать AD-Q4_K_M (Shard 1) + AD-Q5_K_M PLE (Shard 2) + vision-проектор mmproj (FP16), посчитать imatrix и собрать AD-Q4_K_M-Turbo
./scripts/build-turbo-model.sh

# 4. Один раз зарегистрировать локальную модель в OpenCode (безопасно мержит в opencode.jsonc)
./setup-opencode.sh

# 5. Запустить сервер (Web UI + OpenAI-совместимый API на http://127.0.0.1:8080)
./start-server.sh

# 6. Остановить сервер и полностью выгрузить модель из GTT/RAM
./stop-server.sh
```

> **Примечание по `build-turbo-model.sh`:**
> - По умолчанию качает более точный Shard 2 (PLE-таблицу) от `AD-Q5_K_M` (`14.31 GiB`). Если хотите сэкономить 1.2 GiB диска, можно запустить `PLE_TIER=Q4_K_M ./scripts/build-turbo-model.sh` (`13.11 GiB`).
> - Промежуточный исходный `AD-Q4_K_M-00001-of-00002.gguf` удаляется автоматически после сборки `Turbo`; чтобы сохранить его — `KEEP_RAW_Q4=1 ./scripts/build-turbo-model.sh`.
> - По умолчанию также скачивается FP16 vision-проектор `models/mmproj-Qwen4-35B-A3B-F16.gguf` (`0.84 GiB`, нативный FP16 на Radeon 780M) для работы с картинками; чтобы пропустить его — `SKIP_MMPROJ=1`.

---

## Как пользоваться

### 1. Web UI и OpenAI-совместимый API

```bash
./start-server.sh
```

Остановить сервер и полностью выгрузить модель (и KV-кэш) из GPU GTT и RAM:

```bash
./stop-server.sh
```

- Web UI откроется в браузере по адресу `http://127.0.0.1:8080`.
- OpenAI-совместимый endpoint: `http://127.0.0.1:8080/v1/chat/completions`.
- Можно переопределять адрес/порт и передавать любые дополнительные флаги `llama-server`:
  ```bash
  # Доступ по локальной сети на порту 8081 без длинных блоков <think>
  HOST=0.0.0.0 PORT=8081 ./start-server.sh --reasoning off
  ```
- Проверка через `curl`:
  ```bash
  curl http://127.0.0.1:8080/v1/chat/completions \
    -H "Content-Type: application/json" \
    -d '{
      "model": "Qwen4-35B-A3B-Uncensored",
      "messages": [{"role": "user", "content": "Напиши короткий hello world на Rust"}],
      "max_tokens": 256
    }'
  ```

### 2. Интерактивный CLI (текст + картинки)

```bash
./start-cli.sh
# или сразу с изображением:
./start-cli.sh --image path/to/screenshot.png -p "Что на этом скриншоте?"
```

Все оптимизации (1M контекст, Vulkan, MTP `n_max=2`, `QWEN4_MTP_HEAD=q5_k:104000`, `GGML_VK_MAX_NODES_PER_SUBMIT=10000`) и vision-проектор (`-mm`) уже прописаны внутри скрипта.

### 3. Подключение к OpenCode

В репозитории есть скрипт [`setup-opencode.sh`](setup-opencode.sh) и шаблон [`configs/opencode.json`](configs/opencode.json) (под актуальную схему OpenCode v2).

1. **Один раз** зарегистрируйте провайдера `llama-cpp` в OpenCode (скрипт безопасно вливает секцию `providers.llama-cpp` в ваш `~/.config/opencode/opencode.jsonc` или `opencode.json`, делает бэкап `.qwen4.backup`, не трогает существующие провайдеры/MCP/плагины и сразу выполняет `opencode reload`):
   ```bash
   ./setup-opencode.sh
   ```
   - По умолчанию ваша текущая облачная модель по умолчанию **не меняется** — локальная модель просто появляется в списке `/models`.
   - Чтобы сделать её моделью по умолчанию: `./setup-opencode.sh --set-default`.
   - Чтобы удалить провайдера из конфига: `./setup-opencode.sh --remove`.
   - Поддерживает `HOST`/`PORT` (или `--host`/`--port`) и `--config <путь>` (например, для локального `./opencode.json` в проекте).
2. Запускайте локальный сервер, когда хотите работать локально:
   ```bash
   ./start-server.sh
   ```
   *(Для более быстрых точечных правок кода без длинного `<think>` можно запускать `./start-server.sh --reasoning off`, либо переключать reasoning прямо в OpenCode.)*
3. Откройте `opencode` и сразу выберите через `/models`: **`Local llama.cpp (Qwen4 1M)` -> `Qwen4-35B-A3B-Uncensored (1M Turbo)`**.

**Почему в `configs/opencode.json` стоят именно эти параметры (OpenCode v2):**
- `"timeout": 600000`, `"headerTimeout": 600000` (10 мин) и `"chunkTimeout": 120000`: на больших контекстах (`50K–100K+` токенов) первичный prefill идёт `~240 t/s` — увеличенные таймауты не дают OpenCode обрывать ожидание первого токена.
- `"compatibility": { "reasoningField": "reasoning_content", "streamUsage": true }`: корректно мапит поле размышлений и стриминг токенов от `llama-server`.
- `"capabilities"` (`"tools": true`, `"input": ["text", "image"]`, `"output": ["text"]`, `"reasoning": { "supported": true, "toggle": true, "effort": ["low", "high", "xhigh"] }`): включает инструменты, отправку картинок/скриншотов и управление уровнем рассуждений (уровни `low`/`high`/`xhigh` соответствуют Jinja-шаблону Qwen4).
- `"body": { "id_slot": 0 }`: при `-np 1` фиксирует KV-кэш префикса между шагами агента.
- *Совет про фоновые запросы*: если в OpenCode настроен отдельный лёгкий провайдер для заголовков сессий, оставляйте его — при одном слоте (`-np 1`) короткие фоновые запросы с другим системным промптом на локальную модель могут сбрасывать KV-кэш основного чата.

### 4. Переменные окружения и тонкая настройка

| Переменная | По умолчанию | Назначение |
|---|---|---|
| `QWEN4_MTP_HEAD` | `q5_k:104000` | Draft-only шортлист головы MTP (`<тип>:<кол-во строк>`, `off` — отключить). Для стокового `AD-Q5_K_M` (`output.weight = Q8_0`) используйте `q8_0:120000`. |
| `GGML_VK_MAX_NODES_PER_SUBMIT` | `10000` | Батчинг нод в один Vulkan command submit. |
| `GGML_VK_MMV_ID_SUB_ROWS` | `8` | Число строк на workgroup в B-hoisted `MUL_MAT_ID` для `k=512` (`ffn_down_exps`). |
| `GGML_VK_DISABLE_GDN_CPY_FUSION` | *(не задано)* | Задайте `1`, чтобы отключить фьюзинг `GATED_DELTA_NET_CPY` для A/B проверки побитовой точности. |
| `MODEL` | `.../AD-Q4_K_M-Turbo-...` | Переопределить путь к GGUF-модели для `start-server.sh` / `start-cli.sh`. |
| `MMPROJ` | `.../mmproj-Qwen4-35B-A3B-F16.gguf` | Путь к vision-проектору (`-mm`). Автоматически подключается, если файл существует; задайте `MMPROJ=off`, чтобы запускать в text-only режиме и сэкономить `~0.9 GiB` GTT. |
| `STOP_TIMEOUT` | `10` | Таймаут (в секундах) корректного завершения `llama-server` по `SIGTERM` в `stop-server.sh` перед принудительным `SIGKILL`. |

- **Переключиться на нетронутый стоковый `AD-Q5_K_M`** (если скачан в `models/Qwen4-35B-A3B-Uncensored-AD-Q5_K_M/`):
  ```bash
  QWEN4_MTP_HEAD=q8_0:120000 \
  MODEL=./models/Qwen4-35B-A3B-Uncensored-AD-Q5_K_M/Qwen4-35B-A3B-Uncensored-AD-Q5_K_M-00001-of-00002.gguf \
  ./start-server.sh
  ```
- **Опциональный тюнинг частот GPU (Linux, требует `sudo`)**: фиксирует `sclk = 2700 MHz`, убирая редкие провалы на `800 MHz` при холодных NVMe-промахах PLE:
  ```bash
  echo high | sudo tee /sys/class/drm/card1/device/power_dpm_force_performance_level
  ```

---

## Что именно пропатчено в `llama.cpp`

Единый чистый патч лежит в [`patches/llama-cpp-qwen4-rdna3-turbo.patch`](patches/llama-cpp-qwen4-rdna3-turbo.patch) (базовый коммит `dee6fc6a418d9083927f0d525787213f535c8971`, 10 файлов, `+926/-72` строк). Все патчи в рантайме **математически без потерь** (проверены побитовым совпадением на жадном декодировании и точным rejection sampling):

1. **Однодиспатчевый `MUL_MAT_ID` + фьюзинг `MUL_MAT_ID_MUL` + 27-VGPR дедупликация экспертов** (`ggml-vulkan.cpp`, `ggml-vulkan-push-constants.h`, `mul_mat_vec_base.glsl`, `mul_mat_vecq.comp`):
   - Объединяет цикл по токенам батча `B=3` (verify-проход MTP) в один Vulkan-диспатч и включает фьюзинг `MUL_MAT_ID_MUL` (умножение на вес эксперта) для `scale->ne[2] == mul->ne[2]`.
   - Дедуплицирует повторяющиеся эксперты между 3 verify-токенами прямо внутри шейдера без доп. барьеров и без scratch-spills (переписано со скалярными аккумуляторами вместо динамически индексируемых локальных массивов, которые вызывали сброс регистров в DDR5 на Mesa ACO).
   - Выделяет для `k=512` (`ffn_down_exps`, 40 слоёв) отдельный ~27-VGPR B-hoisted потоковый kernel (`rows=8`), а для `k=2048` (`ffn_gate/up_exps`) — `rows=4`. Ускорение `ffn_down_exps`: **`272 -> 181–186 us` (`+50%`)**, экономия **`-4.1 ms/раунд`**.
2. **Фьюзинг `GATED_DELTA_NET + CPY` (`GATED_DELTA_NET_CPY`)** (`ggml-vulkan.cpp`, `gated_delta_net.comp`):
   - На всех 30/30 рекуррентных GDN-слоях обновлённое состояние (`60 MiB`) пишется напрямую в целевой буфер `cache_s_l*` (вместо промежуточной записи + отдельного `CPY` на 120 MiB), а в режиме `rs_replay` при `in_place && n_r == 0` лишняя запись пропускается полностью. Экономия: **`2.05–2.90 ms/раунд`** (`180–240 MiB` трафика DDR5).
3. **Draft-only быстрая голова MTP (`QWEN4_MTP_HEAD`)** (`llama-model.h`, `llama-model.cpp`, `models/qwen4exp.cpp`):
   - Строит в GPU-памяти компактную копию `output_mtp` + индексную таблицу `d2t_mtp` (`GGML_TYPE_I64`) только для графа черновика `graph_mtp` (рассеивание в `248,320` логитов через `ggml_fill(-INF) + ggml_set_rows`).
   - Приоритет шортлиста на 104K: спец/контрол-токены + типографика/математика -> **все 18,580 кириллических токенов** -> топ-84.4K чистого ASCII/кода по порядку BPE-слияний. Строки копируются точным `memcpy` из `output.weight` (нулевое расхождение квантизации).
   - Целевой граф `graph` всегда использует полный нетронутый `model.output` (`248,320`).
4. **Хирургический режим `llama-quantize COPY`** (`llama-quant.cpp`):
   - Позволяет комбинировать побитовое копирование `COPY` с точечными `--tensor-type` / `--output-tensor-type` и останавливаться после Shard 1 (`LLAMA_QUANT_ONLY_SPLIT0=1`), не тратя время на переписывание 14.3 GiB таблицы PLE.

---

## Хирургическая квантизация `AD-Q4_K_M-Turbo`

Только патчами на нетронутом `AD-Q5_K_M` (`26.35 GiB`) скорость упиралась в `29–31 t/s` из-за физического потолка DDR5-5600 (`~77 GB/s`). Послойная KLD-абляция показала точную картину чувствительности `qwen4exp`:

- **MoE-эксперты (`ffn_gate/up/down_exps`, 40 слоёв)**: берутся напрямую из однопроходного BF16-imatrix `AD-Q4_K_M` от AtomicChat (**0 повторных квантизаций**, официальный Mean KL vs BF16 = `0.1048` против `0.0929` у `Q8_0`).
- **Hyper-Connections (`hc_*`, 343 MiB)**: в **2× чувствительнее** остальных dense-тензоров (даже `Q8_0 -> Q6_K` с imatrix роняет acceptance и портит KLD) -> **оставлены 100% в `Q8_0`**.
- **Остальные dense-веса (с imatrix)**: `attn_qkv_gate` & `ffn_*_shexp` -> `Q4_K`, `ssm_out` & `attn_q` & `attn_output` & `output.weight` -> `Q5_K`, роутер `ffn_gate_inp` -> `F16`.
- **Draft-only MTP-слой (`blk.40`)**: `Q5_K` — нулевое влияние на качество целевой модели, при этом включает быстрый 27-VGPR `Q5_K`-шейдер на черновых шагах.
- **Таблица PLE (Shard 2)**: подключена симлинком к `AD-Q5_K_M-00002-of-00002.gguf` (`14.31 GiB`).

---

## Что было проверено и отсеяно

- **ROCm на `gfx1103`**: на decode в `llama.cpp` уступает Mesa RADV на 5–10% и склонен к зависаниям `MES REMOVE_QUEUE` на длинных контекстах.
- **Внешний drafter `DFlash2`**: acceptance на прозе всего `24.5%` (`17.3 t/s`) — значительно хуже встроенного MTP.
- **`IQ4_XS` на MoE**: на RDNA 3 в `MUL_MAT_ID` оказался и медленнее (`35.0` vs `36.5 t/s`), и хуже по PPL, чем `Q4_K`, из-за `K_PER_ITER=32` и LUT-распаковки.
- **KV-кэш `q5_0` вместо `q8_0`**: немного снижает acceptance MTP (`68% -> 56%`).
- **`--spec-draft-n-max 3..5` и агрессивный `ngram-mod` (`4/4/8`)**: переменный размер батча verify ломает реюз одного графа в `llama_context` (`graphs reused` падает в 3–4×), снижая итоговые tok/s.
- **Квантизация `hc_*` ниже `Q8_0` или `blk.40` в `Q4_K`**: ощутимо роняет acceptance и/или KLD.

---

## Структура репозитория

```text
.
├── patches/
│   └── llama-cpp-qwen4-rdna3-turbo.patch   # Все 0%-loss патчи к llama.cpp (база dee6fc6)
├── scripts/
│   ├── setup-llama.sh                      # Клонирование, применение патча и сборка llama.cpp (Vulkan)
│   ├── build-turbo-model.sh                # Скачивание, imatrix и сборка AD-Q4_K_M-Turbo
│   └── calib_corpus.txt                    # Калибровочный корпус (EN + RU + C++/Python) для imatrix
├── configs/
│   └── opencode.json                       # Шаблон конфига OpenCode v2 (1M ctx, vision, tools, reasoning)
├── setup-opencode.sh                       # Безопасное добавление локальной модели в OpenCode + reload
├── start-server.sh                         # Запуск Web UI + OpenAI API на полном контексте 1M
├── stop-server.sh                          # Остановка сервера и выгрузка модели из GTT/RAM
├── start-cli.sh                            # Запуск интерактивного CLI на полном контексте 1M
├── .gitignore                              # Исключает models/, llama.cpp/, deps/, *.gguf
└── README.md
```

## Лицензия и благодарности

- Патчи и скрипты в этом репозитории распространяются под лицензией MIT (совместимо с `llama.cpp`).
- Базовый движок: [`ggml-org/llama.cpp`](https://github.com/ggml-org/llama.cpp).
- Веса модели: [`AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF`](https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF) (Apache-2.0).
