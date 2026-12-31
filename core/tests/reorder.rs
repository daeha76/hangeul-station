// 쪽 순서를 바꿔 저장하기: 쪽마다 용지·글·머리말·꼬리말을 그대로 들고 옮겨지는지
use hwpcore::{Format, HwpDoc, PageStart, ReorderError};
use rhwp::DocumentCore;

/// 다섯 쪽짜리 문서.
/// 1쪽 표지(머리말 없음) · 2~3쪽 머리말 "장A"와 쪽 번호 · 4쪽 가로 A4 · 5쪽 A3, 머리말 "장B"
/// 머리말 "장A"는 구역 한가운데(2쪽 첫 문단)에서 시작하고 4쪽은 그것을 물려받는다.
fn sample(format: Format) -> Vec<u8> {
    let blank = std::fs::read(format!(
        "{}/tests/fixtures/blank.hwp",
        env!("CARGO_MANIFEST_DIR")
    ))
    .unwrap();
    let mut core = DocumentCore::from_bytes(&blank).unwrap();
    for (page, text) in ["표지", "둘째", "셋째", "넷째", "다섯째"]
        .into_iter()
        .enumerate()
    {
        if page > 0 {
            let last = core.document().sections[0].paragraphs.len() - 1;
            let end = core.document().sections[0].paragraphs[last]
                .text
                .chars()
                .count();
            core.insert_page_break_native(0, last, end).unwrap();
        }
        let last = core.document().sections[0].paragraphs.len() - 1;
        core.insert_text_native(0, last, 0, text).unwrap();
    }
    let starts = starts_of(&core);
    assert_eq!(starts.len(), 5);
    // 구역 [1쪽] [2~3쪽] [4쪽] [5쪽]
    for page in [4, 3, 1] {
        clear_break(&mut core, starts[page].para);
        core.split_section_native(0, starts[page].para, 0).unwrap();
    }
    for (section, text) in [(1, "장A"), (3, "장B")] {
        core.create_header_footer_native(section, true, 0).unwrap();
        core.insert_text_in_header_footer_native(section, true, 0, 0, 0, text)
            .unwrap();
    }
    core.set_page_number_position_native(1, 5, 0, true).unwrap();
    core.set_page_def_native(2, r#"{"landscape":true}"#)
        .unwrap();
    core.set_page_def_native(3, r#"{"width":84188,"height":119055}"#)
        .unwrap();
    // 1쪽과 2~3쪽을 한 구역으로 합쳐 머리말이 구역 한가운데에서 시작하게 한다
    core.merge_section_native(1).unwrap();
    core.document_mut().sections[0].paragraphs[starts[1].para].column_type =
        rhwp::model::paragraph::ColumnBreakType::Page;
    match format {
        Format::Hwp => core.export_hwp_native().unwrap(),
        Format::Hwpx => core.export_hwpx_native().unwrap(),
    }
}

fn clear_break(core: &mut DocumentCore, para: usize) {
    let para = &mut core.document_mut().sections[0].paragraphs[para];
    para.column_type = rhwp::model::paragraph::ColumnBreakType::None;
    para.raw_break_type = 0;
}

fn number(json: &str, key: &str) -> f64 {
    let rest = &json[json.find(&format!("\"{key}\":")).unwrap() + key.len() + 3..];
    rest[..rest.find([',', '}']).unwrap()].parse().unwrap()
}

fn starts_of(core: &DocumentCore) -> Vec<PageStart> {
    (0..core.page_count() as usize)
        .map(|page| {
            let json = core.get_position_of_page_native(page).unwrap();
            PageStart {
                section: number(&json, "sec") as usize,
                para: number(&json, "para") as usize,
            }
        })
        .collect()
}

/// 쪽마다 (폭, 높이, 숫자·기호를 뺀 글)
fn pages(core: &DocumentCore) -> Vec<(i64, i64, String)> {
    (0..core.page_count())
        .map(|page| {
            let info = core.get_page_info_native(page).unwrap();
            let text = core.extract_page_text_native(page).unwrap();
            let text = text.chars().filter(|c| c.is_alphabetic()).collect();
            (
                number(&info, "width") as i64,
                number(&info, "height") as i64,
                text,
            )
        })
        .collect()
}

fn reordered(data: &[u8], order: &[usize]) -> Result<DocumentCore, ReorderError> {
    let starts = starts_of(&DocumentCore::from_bytes(data).unwrap());
    let mut doc = HwpDoc::open(data).unwrap();
    doc.reorder_pages(&starts, order)?;
    let bytes = doc.save_verified(doc.source_format()).unwrap();
    assert_eq!(Format::detect(&bytes), Format::detect(data));
    Ok(DocumentCore::from_bytes(&bytes).unwrap())
}

#[test]
fn 용지와_머리말을_들고_옮겨진다() {
    for format in [Format::Hwp, Format::Hwpx] {
        let data = sample(format);
        let before = pages(&DocumentCore::from_bytes(&data).unwrap());
        let texts: Vec<&str> = before.iter().map(|page| page.2.as_str()).collect();
        assert_eq!(
            texts,
            ["표지", "장A둘째", "장A셋째", "장A넷째", "장B다섯째"],
            "{format:?}"
        );
        assert!(
            before[3].0 > before[3].1 && before[4].1 > before[0].1,
            "가로·A3가 아니다: {before:?}"
        );
        for order in [
            [4, 3, 2, 1, 0],
            [1, 2, 3, 4, 0],
            [4, 0, 1, 2, 3],
            [0, 3, 1, 2, 4],
            [2, 0, 4, 1, 3],
        ] {
            let after = pages(&reordered(&data, &order).unwrap());
            let expected: Vec<_> = order.iter().map(|&page| before[page].clone()).collect();
            assert_eq!(after, expected, "{format:?} {order:?}");
        }
    }
}

#[test]
fn 모든_순서에서_쪽이_그대로다() {
    let data = sample(Format::Hwp);
    let before = pages(&DocumentCore::from_bytes(&data).unwrap());
    let mut orders = vec![vec![]];
    for page in 0..5usize {
        orders = orders
            .into_iter()
            .flat_map(|order: Vec<usize>| {
                (0..=order.len()).map(move |at| {
                    let mut next = order.clone();
                    next.insert(at, page);
                    next
                })
            })
            .collect();
    }
    assert_eq!(orders.len(), 120);
    for order in orders {
        let after = pages(&reordered(&data, &order).unwrap());
        let expected: Vec<_> = order.iter().map(|&page| before[page].clone()).collect();
        assert_eq!(after, expected, "{order:?}");
    }
}

#[test]
fn 쪽_번호는_새_순서로_다시_매긴다() {
    let numbers = |core: &DocumentCore| -> Vec<String> {
        (0..core.page_count())
            .map(|page| {
                core.extract_page_text_native(page)
                    .unwrap()
                    .chars()
                    .filter(char::is_ascii_digit)
                    .collect()
            })
            .collect()
    };
    let data = sample(Format::Hwp);
    assert_eq!(
        numbers(&DocumentCore::from_bytes(&data).unwrap()),
        ["", "2", "3", "4", "5"]
    );
    // 번호가 없던 표지는 뒤로 가도 번호가 없다
    assert_eq!(
        numbers(&reordered(&data, &[4, 3, 0, 1, 2]).unwrap()),
        ["1", "2", "", "4", "5"]
    );
}

#[test]
fn 순서가_같으면_고치지_않는다() {
    let data = sample(Format::Hwp);
    let starts = starts_of(&DocumentCore::from_bytes(&data).unwrap());
    let mut doc = HwpDoc::open(&data).unwrap();
    doc.reorder_pages(&starts, &[0, 1, 2, 3, 4]).unwrap();
    assert!(!doc.is_modified());
}

#[test]
fn 맞지_않는_순서는_거절하고_문서를_그대로_둔다() {
    let data = sample(Format::Hwp);
    let starts = starts_of(&DocumentCore::from_bytes(&data).unwrap());
    let mut doc = HwpDoc::open(&data).unwrap();
    let text = doc.full_text();
    for order in [&[0, 1, 2, 3][..], &[0, 1, 2, 3, 3], &[1, 2, 3, 4, 5], &[]] {
        assert!(
            matches!(
                doc.reorder_pages(&starts, order),
                Err(ReorderError::Argument(_))
            ),
            "{order:?}"
        );
    }
    let mut outside = starts.clone();
    outside[4].para = 9999;
    assert!(matches!(
        doc.reorder_pages(&outside, &[4, 3, 2, 1, 0]),
        Err(ReorderError::Argument(_))
    ));
    // 한 문단이 두 쪽에 걸치면(두 쪽의 시작 문단이 같으면) 그 사이는 떼지 못한다
    let mut joined = starts;
    joined[2] = joined[1];
    assert!(matches!(
        doc.reorder_pages(&joined, &[2, 0, 1, 3, 4]),
        Err(ReorderError::Joined(_))
    ));
    assert!(!doc.is_modified());
    assert_eq!(doc.full_text(), text);
}
