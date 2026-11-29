import Foundation

enum DemoContent {
    static let books: [Book] = {
        var first = Book(bookUrl: "demo://local/long-night", name: "长夜里的灯", author: "林舟")
        first.originName = "本地演示"
        first.kind = "当代文学"
        first.latestChapterTitle = "第十八章 · 微光"
        first.totalChapterNum = 42
        first.durChapterIndex = 17

        var second = Book(bookUrl: "demo://local/stars", name: "群星沉默时", author: "顾屿")
        second.originName = "本地演示"
        second.kind = "科幻"
        second.latestChapterTitle = "第七卷 · 返航"
        second.totalChapterNum = 96
        second.durChapterIndex = 63

        var third = Book(bookUrl: "demo://local/mountains", name: "山海入梦来", author: "南声")
        third.originName = "本地演示"
        third.latestChapterTitle = "第十二章 · 海上月"
        third.totalChapterNum = 30
        third.durChapterIndex = 4
        return [first, second, third]
    }()

    static let readerChapters: [BookChapter] = (0..<5).map { index in
        BookChapter(
            url: "demo://chapter/\(index)",
            title: ["第一章 · 雨夜", "第二章 · 灯塔", "第三章 · 潮声", "第四章 · 来信", "第五章 · 天明"][index],
            bookUrl: books[0].bookUrl,
            index: index
        )
    }

    static let readerText = """
    雨落在旧城的瓦檐上，细密得像一封迟到了许多年的信。
    林深推开阁楼的窗，远处的灯塔正越过雾气，一次又一次照亮沉睡的海湾。桌上的书摊开在同一页，纸边压着一枚褪色的蓝色邮票。
    他记得祖父说过，所有没有寄出的故事，最后都会顺着河流抵达海上。
    楼下传来水壶轻响。木质楼梯保存着雨天特有的气味，也保存着这里每个人走过的声音。林深把信纸翻到背面，看见一行很淡的铅笔字：等灯塔第三次亮起，就沿着潮声出发。
    窗外，第一束光穿过雨幕。
    他没有立刻动身，只是把书签夹进那一页。屋里很安静，只有雨水、钟摆，以及某个故事终于开始时微小而确定的回声。
    第二束光掠过海面时，远处出现了一艘白色小船。它没有开灯，却像知道方向一样，稳稳停在旧码头边。
    林深收好信，披上外套。门被推开的瞬间，潮湿的风涌进走廊，也把许多年前那个未完的夜晚重新带回眼前。
    """

    static let bookmarks: [Bookmark] = {
        var first = Bookmark(time: 1_786_989_000_000, bookName: books[0].name, bookAuthor: books[0].author)
        first.chapterIndex = 0
        first.chapterPosition = 48
        first.chapterName = readerChapters[0].title
        first.bookText = "远处的灯塔正越过雾气，一次又一次照亮沉睡的海湾。"
        var second = Bookmark(time: 1_786_989_100_000, bookName: books[0].name, bookAuthor: books[0].author)
        second.chapterIndex = 0
        second.chapterPosition = 186
        second.chapterName = readerChapters[0].title
        second.bookText = "等灯塔第三次亮起，就沿着潮声出发。"
        return [first, second]
    }()

    static let readRecords: [ReadRecord] = {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        func key(_ offset: Int) -> String {
            let date = calendar.date(byAdding: .day, value: offset, to: today) ?? today
            let components = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
        }
        return [
            .init(
                deviceId: "ios-simulator",
                bookName: books[0].name,
                readTime: 5_460_000,
                dailyReadTimes: [key(-2): 1_020_000, key(-1): 1_440_000, key(0): 1_260_000]
            ),
            .init(
                deviceId: "ios-simulator",
                bookName: books[1].name,
                readTime: 2_220_000,
                dailyReadTimes: [key(-4): 720_000, key(-1): 540_000]
            )
        ]
    }()
}
