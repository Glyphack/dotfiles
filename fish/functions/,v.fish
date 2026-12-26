function ,v --description "Video/media workflow helper commands"
    if test (count $argv) -eq 0
        echo "Usage: ,v <command> [args]"
        echo ""
        echo "Commands:"
        echo "  dl <url> [--trim start-end]   Download web ready MP4 via yt-dlp (--trim to cut)"
        echo "  mp3 <file|url>                Convert video/URL to MP3"
        echo "  compress <h264|h265> <file> [crf]   Compress video (default crf 28)"
        echo "  tovid <file>                  Convert MP3 to video with blue background"
        echo "  transcribe <file>             Transcribe to SRT via whisper"
        return 1
    end

    set subcmd $argv[1]
    set -e argv[1]

    switch $subcmd
        case dl
            if test (count $argv) -eq 0
                echo "Usage: ,v dl <url> [--trim start-end]"
                return 1
            end

            set url $argv[1]
            set -e argv[1]

            set trim_arg ""
            if set idx (contains -i -- --trim $argv)
                set trim_val $argv[(math $idx + 1)]
                set -e argv[(math $idx + 1)]
                set -e argv[$idx]
                set trim_arg "--download-sections" "*$trim_val"
            end

            # H.264 video and AAC audio in MP4 play in every browser and web app
            set web_format -S "vcodec:h264,res,acodec:aac" --merge-output-format mp4

            if test -n "$trim_arg"
                yt-dlp $web_format $trim_arg --force-keyframes-at-cuts -o "%(title)s.%(ext)s" "$url"
            else
                yt-dlp $web_format -o "%(title)s.%(ext)s" "$url"
            end

        case mp3
            if test (count $argv) -eq 0
                echo "Usage: ,v mp3 <file|url>"
                return 1
            end

            set input_file $argv[1]
            set url $input_file

            if string match -q 'https*' $input_file
                set temp_video "/tmp/vid_to_mp3_"(random)
                yt-dlp -o $temp_video "$url" >/dev/null 2>&1

                if test $status -ne 0
                    echo "Error: Download failed" >&2
                    return 1
                end

                set downloaded_file (ls $temp_video.* 2>/dev/null | head -n 1)

                if test -z "$downloaded_file"
                    echo "Error: Download failed" >&2
                    return 1
                end

                set input_file $downloaded_file
                set output_file (yt-dlp --get-filename -o '%(title)s.mp3' "$url" 2>/dev/null)
            else
                set output_file (path change-extension 'mp3' $input_file)
            end

            ffmpeg -y -i $input_file -vn -acodec mp3 $output_file >/dev/null 2>&1

            if test $status -ne 0
                echo "Error: Conversion failed" >&2
                if test -n "$downloaded_file"
                    rm -f $downloaded_file
                end
                return 1
            end

            if test -n "$downloaded_file"
                rm -f $downloaded_file
            end

            echo $output_file

        case compress
            if test (count $argv) -lt 2
                echo "Usage: ,v compress <h264|h265> <file> [crf]"
                return 1
            end

            set codec $argv[1]
            set input_file $argv[2]
            set crf 28
            if test (count $argv) -ge 3
                set crf $argv[3]
            end

            set output_file (path change-extension '' $input_file)-small.mp4

            switch $codec
                case h264
                    ffmpeg -i $input_file -c:v libx264 -tag:v avc1 -movflags faststart \
                        -crf $crf -preset slow -c:a aac -b:a 128k $output_file
                case h265
                    ffmpeg -i $input_file -c:v libx265 -tag:v hvc1 -movflags faststart \
                        -crf $crf -preset medium -c:a aac -b:a 128k $output_file
                case '*'
                    echo "Unknown codec: $codec (use h264 or h265)"
                    return 1
            end

        case tovid
            if test (count $argv) -eq 0
                echo "Usage: ,v tovid <file>"
                return 1
            end

            ffmpeg -f lavfi -i color=c=blue:s=1280x720 -i $argv[1] -shortest -fflags +shortest output.mp4

        case transcribe
            if test (count $argv) -eq 0
                echo "Usage: ,v transcribe <file>"
                return 1
            end

            set video_file $argv[1]
            set model_file ~/.cache/whisper/ggml-large-v3-q5_0.bin

            if not test -f "$video_file"
                echo "Error: File '$video_file' not found"
                return 1
            end

            set video_path (realpath "$video_file")

            if not test -f "$model_file"
                echo "Downloading whisper model..."
                mkdir -p (path dirname "$model_file")
                curl -f -o "$model_file.part" -L 'https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-q5_0.bin?download=true'
                and mv "$model_file.part" "$model_file"
                or begin
                    echo "Error: Model download failed" >&2
                    return 1
                end
            end

            echo "Converting video to wav..."
            ffmpeg -i "$video_path" -ar 16000 /tmp/input.wav

            echo "Transcribing..."
            whisper-cli -m "$model_file" -f /tmp/input.wav -l fa --task transcribe --output-srt

            rm /tmp/input.wav

            echo "Done! SRT file created in /tmp"

        case '*'
            echo "Unknown command: $subcmd"
            ,v
            return 1
    end
end
