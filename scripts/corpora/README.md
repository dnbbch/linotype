# Корпуса для обучения модели

Скрипт `train_model.py` умеет скачивать данные автоматически через Leipzig Corpora Collection.
Чтобы использовать собственные корпуса, выполните из корня проекта

```bash
python3 scripts/train_model.py \
  --ru-corpus /path/to/russian_sentences.txt \
  --en-corpus /path/to/english_sentences.txt
```

## Автоматически скачиваемые корпуса

- **Русский**: Leipzig Corpora `rus_news_2020_1M`
- **Английский**: Leipzig Corpora `eng_news_2020_1M`

По умолчанию обучение использует до 500 000 предложений на язык. Данные сохраняются в эту папку (`scripts/corpora/`).

## Ожидаемый формат файлов (при использовании своих)

Один текст/предложение на строку, кодировка UTF-8:
```
Привет, это пример текста.
Hello, this is an example text.
```
