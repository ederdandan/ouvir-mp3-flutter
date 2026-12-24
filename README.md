# Ouvir MP3 — Separador (protótipo Flutter)

Protótipo pra medir, no aparelho real, a separação de instrumentos
(HTDemucs 6 trilhas) fora do navegador: escolher o MP3, separar
1 minuto ou a música toda com XNNPACK, NNAPI ou processador, ver o
tempo por trecho e ouvir as trilhas geradas.

O modelo de 136 MB baixa uma vez do Hugging Face e fica no aparelho.

## Cifra: motor BTC (nuvem) e reserva local

Desde a v0.19 a cifra vem do motor de acordes BTC rodando na nuvem
(junto com a separação, ou pelo botão "Refazer cifra" na aba Cifra,
sem reseparar). O motor do aparelho continua como reserva: se a
nuvem falhar, a cifra exibida é a local e a tela avisa qual motor
gerou a cifra. A cifra do aparelho fica guardada no projeto pra
dupla conferência (✓/⚠) contra a do motor novo.

Crédito: motor de acordes BTC (ISMIR 2019) · uso não comercial.
