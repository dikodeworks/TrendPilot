# Webhook Ingest

`POST https://<n8n>/webhook/trendpilot/ingest`
Header: `X-API-Key: <secret>` (credential *TrendPilot API Key*)

## Body

```json
{
  "platform": "tiktok",
  "source": "apify_hashtag",
  "matched_term": "kulinerjakarta",
  "items": [
    {
      "id": "7312345678901234567",
      "url": "https://www.tiktok.com/@akun/video/7312345678901234567",
      "author": "akun",
      "desc": "Seblak level 10 #kulinerjakarta #fyp",
      "hashtags": ["kulinerjakarta", "fyp"],
      "createTime": 1764547200,
      "views": 120000,
      "likes": 8400,
      "comments": 310,
      "shares": 95
    }
  ]
}
```

| Field | Wajib | Catatan |
|---|---|---|
| `platform` | ✓ | kode di tabel `platforms` (`tiktok`, `x`, `facebook`, …) |
| `items[]` | ✓ | 1–2000 item |
| `items[].external_id` / `id` | ✓ | ID unik di platform |
| `items[].body` / `text` / `caption` / `desc` | | hashtag di teks diekstrak otomatis |
| `items[].hashtags` | | boleh dengan/tanpa `#` |
| `items[].published_at` / `createTime` / `timestamp` | | ISO 8601 atau unix detik/milidetik |
| `views`, `likes`, `comments`, `shares` | | angka atau string angka |
| `source`, `matched_term` | | untuk pelacakan |

## Respons

```json
{ "items_in": 1, "items_new": 1 }
```

Platform yang tidak dikenal ditolak oleh database (foreign key ke `platforms`).
