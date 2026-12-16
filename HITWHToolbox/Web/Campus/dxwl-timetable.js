    function readCards() {
        if (!document.body) return null;

        const text = document.body.innerText;
        if (!text || text.length > 250000) return null;
        const cards = text.split(/实验名称\s*[:：]?\s*/).slice(1);
        if (!cards.length || cards.length > 300) return null;
        const rows = [];
        for (const card of cards) {
            const time = card.match(/^([\s\S]{1,240}?)\s*上课时间\s*[:：]?\s*(\d{4}-\d{2}-\d{2})\s*((?:[01]\d|2[0-3]):[0-5]\d(?::[0-5]\d)?)\s*(?:第\s*(\d{1,2})\s*周)?\s*((?:星期|周)[一二三四五六日天])?/);
            const lab = card.match(/实验室名称\s*[:：]?\s*([\s\S]{0,240}?)\s*实验室地址\s*[:：]?\s*([\s\S]{0,240}?)\s*座位号\s*[:：]?\s*(\d+)?/);
            if (!time || !lab || !time[1].trim()) return null;
            const row = {
                subjectName: time[1].trim(), classDate: time[2], startTime: time[3],
                eduWeek: Number(time[4] || 0), dayWeek: time[5] || "",
                labName: lab[1].trim(), labAddress: lab[2].trim(), tableNo: lab[3] || ""
            };
            const status = card.slice(lab.index + lab[0].length);
            if (status.includes("免预考核")) row.examPass = "免预考核";
            rows.push(row);
        }
        return {status: "ok_page", rows};
    }


return JSON.stringify(readCards());
